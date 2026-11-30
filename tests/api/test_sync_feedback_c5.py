# -*- coding: utf-8 -*-
"""C5 反馈通道测试（POST /api/hardware/sync → results[].feedback，T26 a 路）

验收规矩（契约 C5）：
- 仅落库成功（ok / late_sync / reassigned_default）且 timestamp 为今天的记录生成反馈，
  每请求最多 1 条（取最新）；历史补传 / needs_confirmation / duplicate / rejected_member
  一律无 feedback
- feedback ≤20 字由后端保证；生成失败/超时不阻塞落库（宁缺勿滥）
- member_name 随逐条结果返回；member_id 空的反馈按账号本人档案生成
"""
import uuid
from datetime import datetime, timedelta

import pytest

import shared.services.feedback_service as feedback_service
from shared.models.water_models import WaterIntakeRecord


def _sync(client, token, body):
    return client.post(
        "/api/hardware/sync",
        headers={"Authorization": f"Bearer {token}"},
        json=body,
    ).json()


def _now_iso():
    return datetime.now().isoformat()


def _one(**kw):
    base = {"type": "water", "amount_ml": 250, "timestamp": _now_iso()}
    base.update(kw)
    return base


def _results(r):
    data = r["data"] or {}
    return data.get("results") or data.get("details") or []


@pytest.fixture
def fake_feedback(monkeypatch):
    """注入桩生成器：记录调用参数，返回固定文本（不走 LLM）"""
    calls = []

    def _gen(db, user_id, member_id, record_desc):
        calls.append({"user_id": user_id, "member_id": member_id, "desc": record_desc})
        return "奶奶中午蛋白够了，晚上加青菜"

    monkeypatch.setattr(feedback_service, "generate_feedback_text", _gen)
    return calls


# ------------------------------------------------------------
# 生成条件与"最多 1 条"
# ------------------------------------------------------------

def test_feedback_on_today_ok_record(family, robot_device, client, db_session, fake_feedback):
    """今天的 ok 记录 → 该条带 member_name + feedback（≤20 字）"""
    grand = family["members"][0]
    r = _sync(client, robot_device.device_token, {
        "user_id": family["user"].id,
        "records": [_one(member_id=grand.id, attributed_by="voice_name",
                         client_uuid=str(uuid.uuid4()))],
    })
    item = _results(r)[0]
    assert item["status"] == "ok"
    assert item["member_name"] == "奶奶"
    assert item["feedback"] == "奶奶中午蛋白够了，晚上加青菜"
    assert len(item["feedback"]) <= 20  # 后端保证，硬件不截断

    # 生成器收到成员上下文：点名成员
    assert fake_feedback and fake_feedback[0]["member_id"] == grand.id


def test_feedback_only_latest_one_per_request(family, robot_device, client, db_session, fake_feedback):
    """一次请求多条今天记录 → 只有最新一条带 feedback（C5 预算约束）"""
    r = _sync(client, robot_device.device_token, {
        "user_id": family["user"].id,
        "records": [
            _one(amount_ml=200, timestamp=(datetime.now() - timedelta(minutes=5)).isoformat(),
                 client_uuid=str(uuid.uuid4())),
            _one(amount_ml=300, timestamp=datetime.now().isoformat(),
                 client_uuid=str(uuid.uuid4())),
        ],
    })
    items = _results(r)
    assert len(items) == 2
    with_feedback = [i for i in items if i.get("feedback")]
    assert len(with_feedback) == 1
    # 最新一条：生成器收到的本次记录描述是后一条（饮水300ml）
    assert fake_feedback[-1]["desc"] == "饮水300ml"


def test_feedback_absent_for_history_record(family, robot_device, client, db_session, fake_feedback):
    """离线补传的历史记录（时间戳非今天）→ 无 feedback（late_sync 也不播）"""
    r = _sync(client, robot_device.device_token, {
        "user_id": family["user"].id,
        "records": [_one(timestamp=(datetime.now() - timedelta(days=10)).isoformat(),
                         client_uuid=str(uuid.uuid4()))],
    })
    item = _results(r)[0]
    assert item["status"] == "late_sync"
    assert not item.get("feedback")
    assert fake_feedback == []  # 生成器根本不该被调用


def test_feedback_absent_for_duplicate(family, robot_device, client, db_session, fake_feedback):
    """duplicate（补传命中已落库）→ feedback=null，静默视为成功"""
    uid = str(uuid.uuid4())
    _sync(client, robot_device.device_token, {
        "user_id": family["user"].id,
        "records": [_one(client_uuid=uid)],
    })
    r = _sync(client, robot_device.device_token, {
        "user_id": family["user"].id,
        "records": [_one(client_uuid=uid)],
    })
    item = _results(r)[0]
    assert item["status"] == "duplicate"
    assert not item.get("feedback")


def test_feedback_absent_for_rejected_member(family, robot_device, client, db_session, fake_feedback):
    """rejected_member（串号拒绝不落库）→ 无 feedback"""
    r = _sync(client, robot_device.device_token, {
        "user_id": family["user"].id,
        "records": [_one(member_id=999999, client_uuid=str(uuid.uuid4()))],
    })
    item = _results(r)[0]
    assert item["status"] == "rejected_member"
    assert not item.get("feedback")
    assert fake_feedback == []


def test_feedback_absent_for_needs_confirmation(family, robot_device, client, db_session, fake_feedback):
    """needs_confirmation（未入库）→ 无 feedback"""
    r = _sync(client, robot_device.device_token, {
        "user_id": family["user"].id,
        "records": [{"type": "food", "food_name": "未知食物", "meal_type": 1,
                     "timestamp": _now_iso(), "client_uuid": str(uuid.uuid4())}],
    })
    item = _results(r)[0]
    assert item["status"] == "needs_confirmation"
    assert not item.get("feedback")


# ------------------------------------------------------------
# 生成对象与兜底
# ------------------------------------------------------------

def test_feedback_absent_for_reassigned_default(family, robot_device, client, db_session, fake_feedback):
    """reassigned_default（成员停用回落落库）→ 无 feedback（契约 C5 308 行字面）"""
    grand = family["members"][0]
    grand.is_active = False
    db_session.commit()
    r = _sync(client, robot_device.device_token, {
        "user_id": family["user"].id,
        "records": [_one(member_id=grand.id, client_uuid=str(uuid.uuid4()))],
    })
    item = _results(r)[0]
    assert item["status"] == "reassigned_default"
    assert not item.get("feedback")
    assert fake_feedback == []


def test_feedback_member_none_uses_account(family, robot_device, client, db_session, fake_feedback):
    """member_id 空（归属账号本人）→ 反馈按账号本人档案生成（PRD §5.3 回落规则）"""
    r = _sync(client, robot_device.device_token, {
        "user_id": family["user"].id,
        "records": [_one(client_uuid=str(uuid.uuid4()))],
    })
    item = _results(r)[0]
    assert item["status"] == "ok"
    assert item["feedback"]
    assert fake_feedback[0]["member_id"] is None


def test_feedback_generator_failure_does_not_block(family, robot_device, client, db_session, monkeypatch):
    """生成超时/失败 → feedback 缺失但落库成功（宁缺勿滥，不阻塞 sync）"""

    def _boom(db, user_id, member_id, record_desc):
        raise TimeoutError("llm timeout")

    monkeypatch.setattr(feedback_service, "generate_feedback_text", _boom)
    r = _sync(client, robot_device.device_token, {
        "user_id": family["user"].id,
        "records": [_one(client_uuid=str(uuid.uuid4()))],
    })
    assert r["success"] is True
    item = _results(r)[0]
    assert item["status"] == "ok"
    assert not item.get("feedback")
    rec = (
        db_session.query(WaterIntakeRecord)
        .filter(WaterIntakeRecord.user_id == family["user"].id)
        .order_by(WaterIntakeRecord.id.desc())
        .first()
    )
    assert rec is not None  # 落库不受影响


def test_feedback_hard_truncated_to_20_chars(family, robot_device, client, db_session, monkeypatch):
    """生成超长 → 后端截断到 20 字（契约：≤20 字由后端保证）"""

    def _long(db, user_id, member_id, record_desc):
        return "这是一段明显超过二十个字的反馈文本需要被后端截断保证契约约束成立"

    monkeypatch.setattr(feedback_service, "generate_feedback_text", _long)
    r = _sync(client, robot_device.device_token, {
        "user_id": family["user"].id,
        "records": [_one(client_uuid=str(uuid.uuid4()))],
    })
    item = _results(r)[0]
    assert item["feedback"] and len(item["feedback"]) <= 20


def test_member_name_present_without_feedback(family, robot_device, client, db_session, monkeypatch):
    """member_name 是逐条字段（Phase 1 交付）：即使无 feedback 也要带成员名"""

    def _none(db, user_id, member_id, record_desc):
        return None  # 生成器放弃

    monkeypatch.setattr(feedback_service, "generate_feedback_text", _none)
    grand = family["members"][0]
    r = _sync(client, robot_device.device_token, {
        "user_id": family["user"].id,
        "records": [_one(member_id=grand.id, client_uuid=str(uuid.uuid4()))],
    })
    item = _results(r)[0]
    assert item["status"] == "ok"
    assert item["member_name"] == "奶奶"
    assert not item.get("feedback")
