# -*- coding: utf-8 -*-
"""称呼解析服务单元测试（T9 / 契约 C3：ASR 文本 → 成员）

验收规矩：匹配不到不猜（resolved=false + reason），同义组跨组不互通，
confidence 供设备端 C5 播报分档（阈值 0.8）。
"""
import pytest

from shared.models.family_models import FamilyMember
from shared.services.name_resolution_service import (
    normalize_text, resolve_member_by_text, MAX_RESOLVE_TEXT_LENGTH,
)


def _add_member(db, home_user_id, name, alias=None, is_active=True):
    m = FamilyMember(
        home_user_id=home_user_id, display_name=name,
        alias=alias, is_active=is_active,
    )
    db.add(m)
    db.commit()
    return m


# ------------------------------------------------------------
# 归一化（大小写 / 全半角 / 空白与标点）
# ------------------------------------------------------------

def test_normalize_fullwidth_to_halfwidth_and_casefold():
    """全角英文与大小写：ＭＯＭ → mom（归一化后同词命中）"""
    assert normalize_text("Ｍｏｍ") == normalize_text("mom")


def test_normalize_strips_whitespace_and_punctuation():
    """ASR 可能带空格/标点："给 奶奶，记一杯水" 归一化后连续可匹配"""
    assert normalize_text("给 奶奶，记一杯水！") == "给奶奶记一杯水"


# ------------------------------------------------------------
# 命中路径（display_name / alias）
# ------------------------------------------------------------

def test_resolve_display_name_hit(family, db_session):
    """"给奶奶记一杯水" → 命中 display_name=奶奶，confidence≥0.8（C5 高置信度档）"""
    r = resolve_member_by_text(db_session, family["user"].id, "给奶奶记一杯水")
    assert r["resolved"] is True
    assert r["member_id"] == family["members"][0].id
    assert r["display_name"] == "奶奶"
    assert r["confidence"] >= 0.8


def test_resolve_alias_hit(family, db_session):
    """"妈妈喝了水" → 经 alias"妈妈" 命中奶奶（alias 命中 confidence 同样≥0.8）"""
    r = resolve_member_by_text(db_session, family["user"].id, "妈妈喝了水")
    assert r["resolved"] is True
    assert r["member_id"] == family["members"][0].id
    assert r["confidence"] >= 0.8


def test_resolve_hit_after_normalization(family, db_session):
    """带空格与标点的 ASR 文本归一化后仍命中"""
    r = resolve_member_by_text(db_session, family["user"].id, "给 爸爸，记个饭")
    assert r["resolved"] is True
    assert r["member_id"] == family["members"][1].id


# ------------------------------------------------------------
# 未命中路径（不猜：no_match / ambiguous / inactive）
# ------------------------------------------------------------

def test_resolve_no_calling_returns_no_match(family, db_session):
    """"记一杯水" 无任何称呼 → no_match，硬件沿用当前成员不阻断"""
    r = resolve_member_by_text(db_session, family["user"].id, "记一杯水")
    assert r == {"resolved": False, "reason": "no_match"}


def test_resolve_unregistered_calling_returns_no_match(family, db_session):
    """避雷 §51：登记"老婆"发"我妈"不命中——同义组跨组不互通，预期行为

    用独立家庭隔离验证（fixture 家庭奶奶 alias"妈" 被"我妈"子串命中属合法命中）。
    """
    from shared.models.user_models import User

    other = User(username="test_synonym_group", password_hash="x", status=1)
    db_session.add(other)
    db_session.commit()
    _add_member(db_session, other.id, "媳妇", alias="老婆,夫人")
    r = resolve_member_by_text(db_session, other.id, "我妈今天吃了什么")
    assert r == {"resolved": False, "reason": "no_match"}


def test_resolve_ambiguous_when_alias_shared(family, db_session):
    """两个成员登记同一称呼 → ambiguous，不猜"""
    _add_member(db_session, family["user"].id, "大宝", alias="宝宝")
    _add_member(db_session, family["user"].id, "二宝", alias="宝宝")
    r = resolve_member_by_text(db_session, family["user"].id, "给宝宝记点水")
    assert r == {"resolved": False, "reason": "ambiguous"}


def test_resolve_inactive_only_returns_inactive(family, db_session):
    """称呼只命中已停用成员 → reason=inactive（不回落、不猜）"""
    _add_member(db_session, family["user"].id, "老王", alias="王叔", is_active=False)
    r = resolve_member_by_text(db_session, family["user"].id, "给王叔记个饭")
    assert r == {"resolved": False, "reason": "inactive"}


def test_resolve_active_wins_over_inactive_same_calling(family, db_session):
    """同称呼既有启用又有停用成员 → 启用者正常命中，不判 inactive"""
    _add_member(db_session, family["user"].id, "老王", alias="王叔", is_active=False)
    active = _add_member(db_session, family["user"].id, "小王", alias="王叔")
    r = resolve_member_by_text(db_session, family["user"].id, "给王叔记个饭")
    assert r["resolved"] is True
    assert r["member_id"] == active.id


def test_resolve_other_family_text_no_match(family, db_session):
    """别家的成员称呼对本家庭不可见（家庭隔离）"""
    from shared.models.user_models import User

    other = User(username="test_resolve_other", password_hash="x", status=1)
    db_session.add(other)
    db_session.commit()
    _add_member(db_session, other.id, "隔壁老李", alias="李叔")
    r = resolve_member_by_text(db_session, family["user"].id, "给李叔记个饭")
    assert r == {"resolved": False, "reason": "no_match"}


# ------------------------------------------------------------
# 边界（超长 / 空）
# ------------------------------------------------------------

def test_resolve_oversize_text_returns_no_match(family, db_session):
    """text 超 200 字符 → resolved=false（契约 C3：超长返回 resolved=false）"""
    r = resolve_member_by_text(db_session, family["user"].id, "奶" * (MAX_RESOLVE_TEXT_LENGTH + 1))
    assert r == {"resolved": False, "reason": "no_match"}


def test_resolve_empty_text_returns_no_match(family, db_session):
    """空文本（ASR 静音兜底）→ no_match"""
    assert resolve_member_by_text(db_session, family["user"].id, "") == {
        "resolved": False, "reason": "no_match",
    }
    assert resolve_member_by_text(db_session, family["user"].id, "，。！ ") == {
        "resolved": False, "reason": "no_match",
    }
