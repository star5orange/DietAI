# -*- coding: utf-8 -*-
"""deep_chat 成员点名参数测试（T17 / 契约 C3 衔接）

验收规矩：
- 设备语音点名携带 target_member_id，Router 校验后放入 LangGraph configurable
  （configurable 由 Router 组装，设备不直接传）
- §38 三条约束：member_id 不进 args_schema，模型输出称呼、后端解析校验，防编造防串号
- 串号/停用成员 → 不猜，忽略并按当前成员处理（不阻断对话）
- 宠物会话全链路免疫（session_type=6 不接受成员点名）
"""
import pytest
from types import SimpleNamespace

import routers.deep_router as deep_router_module


class _StubAgent:
    """捕获 Router 组装的 config 与 messages（不走真实 LangGraph）"""

    def __init__(self):
        self.captured_config = None
        self.captured_messages = None

    async def aget_state(self, config):
        return SimpleNamespace(values={"messages": []})

    async def astream(self, messages, config=None, stream_mode=None):
        self.captured_config = config
        self.captured_messages = messages
        yield ("updates", {})


@pytest.fixture
def stub_agent(monkeypatch):
    stub = _StubAgent()
    monkeypatch.setattr(deep_router_module, "_get_cached_agent", lambda: stub)
    return stub


def _chat(client, token, body):
    resp = client.post(
        "/api/deep/chat",
        headers={"Authorization": f"Bearer {token}"},
        json=body,
    )
    assert resp.status_code == 200
    return resp


# ------------------------------------------------------------
# target_member_id → configurable（Router 组装）
# ------------------------------------------------------------

def test_target_member_in_configurable(family, user_token, client, stub_agent):
    """有效成员 → configurable.target_member_id 注入，模型 system prompt 含对象与称呼表"""
    grandma = family["members"][0]
    _chat(client, user_token, {"message": "你好", "target_member_id": grandma.id})

    cfg = stub_agent.captured_config["configurable"]
    assert cfg["target_member_id"] == grandma.id

    system_prompt = stub_agent.captured_messages["messages"][0]["content"]
    assert "奶奶" in system_prompt       # 称呼表/对象注入
    assert str(grandma.id) not in system_prompt  # §38：ID 不进模型


def test_no_target_param_absent_in_configurable(family, user_token, client, stub_agent):
    """不传 target_member_id（点名失败沿用当前成员）→ configurable 无该键"""
    _chat(client, user_token, {"message": "你好"})
    assert "target_member_id" not in stub_agent.captured_config["configurable"]


def test_cross_family_target_ignored(family, user_token, client, stub_agent, db_session):
    """串号成员（别家庭）→ 不猜不阻断：忽略，按当前成员处理"""
    from shared.models.user_models import User
    from shared.models.family_models import FamilyMember

    other = User(username="test_deep_other", password_hash="x", status=1)
    db_session.add(other)
    db_session.commit()
    foreign = FamilyMember(home_user_id=other.id, display_name="别人家的")
    db_session.add(foreign)
    db_session.commit()

    _chat(client, user_token, {"message": "你好", "target_member_id": foreign.id})
    assert "target_member_id" not in stub_agent.captured_config["configurable"]


def test_inactive_target_ignored(family, user_token, client, stub_agent, db_session):
    """停用成员 → 忽略（不可新增归属，对话按当前成员处理）"""
    m = family["members"][1]
    m.is_active = False
    db_session.commit()
    _chat(client, user_token, {"message": "你好", "target_member_id": m.id})
    assert "target_member_id" not in stub_agent.captured_config["configurable"]


def test_pet_session_ignores_target(family, user_token, client, stub_agent):
    """宠物会话全链路免疫：session_type=6 不接受成员点名"""
    grandma = family["members"][0]
    _chat(client, user_token, {
        "message": "你好", "session_type": "6", "target_member_id": grandma.id,
    })
    assert "target_member_id" not in stub_agent.captured_config["configurable"]


# ------------------------------------------------------------
# 2.6：App 文本点名 + 会话延续
# ------------------------------------------------------------

def _extract_session_id(resp):
    for line in resp.text.splitlines():
        if '"session_id"' in line:
            import json

            return json.loads(line[len("data: "):])["data"]["session_id"]
    return None


def test_message_text_resolve_injects_member(family, user_token, client, stub_agent):
    """App 文本点名（C3 250：Agent 链路内解析，同一套实现）：消息含称呼 → configurable 注入"""
    grandma = family["members"][0]
    _chat(client, user_token, {"message": "给奶奶记一杯水"})
    assert stub_agent.captured_config["configurable"]["target_member_id"] == grandma.id


def test_session_continuation_keeps_member(family, user_token, client, stub_agent):
    """会话延续：点名轮之后，量词追问二轮（"250克"无称呼）沿用上一轮成员"""
    grandma = family["members"][0]
    resp = client.post(
        "/api/deep/chat",
        headers={"Authorization": f"Bearer {user_token}"},
        json={"message": "给奶奶记一碗饭"},
    )
    session_id = _extract_session_id(resp)
    assert session_id is not None

    _chat(client, user_token, {"message": "250克", "session_id": session_id})
    assert stub_agent.captured_config["configurable"]["target_member_id"] == grandma.id


def test_no_calling_no_continuation(family, user_token, client, stub_agent):
    """全新会话无称呼、无点名 → 不注入成员（不猜）"""
    _chat(client, user_token, {"message": "你好"})
    assert "target_member_id" not in stub_agent.captured_config["configurable"]
