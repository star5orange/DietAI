# -*- coding: utf-8 -*-
"""称呼解析接口测试（T9 / 契约 C3：POST /api/family/members/resolve）

验收规矩：双模式鉴权（App JWT / device_token）；硬件只传 ASR 原文；
未命中 success=true + resolved=false（不阻断记录，不猜）。
"""
import pytest


def _resolve(client, token, text):
    return client.post(
        "/api/family/members/resolve",
        headers={"Authorization": f"Bearer {token}"},
        json={"text": text},
    ).json()


# ------------------------------------------------------------
# 命中（App JWT 模式）
# ------------------------------------------------------------

def test_resolve_hit_by_display_name(family, user_token, client):
    """"给奶奶记一杯水" → resolved=true + member_id/display_name/confidence"""
    r = _resolve(client, user_token, "给奶奶记一杯水")
    assert r["success"] is True
    assert r["data"]["resolved"] is True
    assert r["data"]["member_id"] == family["members"][0].id
    assert r["data"]["display_name"] == "奶奶"
    assert r["data"]["confidence"] >= 0.8


def test_resolve_no_match_returns_success_false_resolved(family, user_token, client):
    """无称呼 → HTTP 200 + success=true + resolved=false（硬件沿用当前成员）"""
    r = _resolve(client, user_token, "记一杯水")
    assert r["success"] is True
    assert r["data"] == {"resolved": False, "reason": "no_match"}


def test_resolve_ambiguous_payload(family, user_token, client, db_session):
    """同称呼两个成员 → resolved=false + reason=ambiguous"""
    from shared.models.family_models import FamilyMember

    db_session.add(FamilyMember(home_user_id=family["user"].id, display_name="大宝", alias="宝宝"))
    db_session.add(FamilyMember(home_user_id=family["user"].id, display_name="二宝", alias="宝宝"))
    db_session.commit()
    r = _resolve(client, user_token, "给宝宝记点水")
    assert r["success"] is True
    assert r["data"] == {"resolved": False, "reason": "ambiguous"}


def test_resolve_oversize_text_not_422(family, user_token, client):
    """超 200 字符不报 422，返回 resolved=false（契约：超长返回 resolved=false）"""
    r = _resolve(client, user_token, "水" * 300)
    assert r["success"] is True
    assert r["data"]["resolved"] is False


# ------------------------------------------------------------
# 设备模式（device_token）
# ------------------------------------------------------------

def test_resolve_with_device_token(family, device_token, client):
    """设备调 resolve：家庭由 device_token 决定，命中自己家庭的成员"""
    r = _resolve(client, device_token, "给奶奶记一杯水")
    assert r["success"] is True
    assert r["data"]["resolved"] is True
    assert r["data"]["member_id"] == family["members"][0].id


# ------------------------------------------------------------
# 鉴权
# ------------------------------------------------------------

def test_resolve_without_token_rejected(client):
    """无令牌 → 401（resolve 是设备/App 专用，不开放匿名）"""
    resp = client.post("/api/family/members/resolve", json={"text": "给奶奶记一杯水"})
    assert resp.status_code == 401
