# -*- coding: utf-8 -*-
"""成员上下文 Prompt 构建单元测试（T17 / PRD F9 按对象加载档案）

验收规矩：称呼表来自家庭启用成员；指定对象时档案按 T16 规则
（成员专属 + 账号级，禁止多成员合并）；无成员账号返回空（prompt 与现状一致）。
"""
import pytest
from datetime import date

from shared.models.user_models import Allergy, Disease, HealthGoal
from shared.services.member_context_service import build_member_context_prompt


@pytest.fixture
def grandma_allergy(family, db_session):
    """奶奶的成员专属过敏 + 账号级过敏各一条（T16 scope 验证）"""
    grandma = family["members"][0]
    member_allergy = Allergy(
        user_id=family["user"].id, member_id=grandma.id,
        allergen_type=1, allergen_name="花生", severity_level=2,
    )
    account_allergy = Allergy(
        user_id=family["user"].id, member_id=None,
        allergen_type=1, allergen_name="芒果", severity_level=1,
    )
    db_session.add_all([member_allergy, account_allergy])
    db_session.commit()
    return member_allergy


# ------------------------------------------------------------
# 称呼表
# ------------------------------------------------------------

def test_prompt_lists_active_members_with_alias(family, db_session):
    """称呼表列出启用成员与其别称（模型据此识别称呼，member_id 不出现）"""
    prompt = build_member_context_prompt(db_session, family["user"].id)
    assert "奶奶" in prompt and "妈妈" in prompt
    assert "爸爸" in prompt and "小宝" in prompt
    assert str(family["members"][0].id) not in prompt  # §38：ID 不进模型


def test_prompt_excludes_inactive_members(family, db_session):
    """停用成员不进称呼表（不可再新增归属，模型不应识别它）"""
    family["members"][2].is_active = False
    db_session.commit()
    prompt = build_member_context_prompt(db_session, family["user"].id)
    assert "小宝" not in prompt


def test_prompt_empty_family_returns_empty(family_user, db_session):
    """无成员账号 → 空字符串（prompt 与现状一致，不加成员区块）"""
    assert build_member_context_prompt(db_session, family_user.id) == ""


# ------------------------------------------------------------
# 按对象加载档案（F9）
# ------------------------------------------------------------

def test_prompt_target_member_loads_profile(family, db_session, grandma_allergy):
    """指定服务对象 → 档案摘要含成员专属过敏 + 账号级过敏（T16 scope）"""
    grandma = family["members"][0]
    prompt = build_member_context_prompt(db_session, family["user"].id, grandma.id)
    assert "本轮" in prompt and "奶奶" in prompt
    assert "花生" in prompt   # 成员专属
    assert "芒果" in prompt   # 账号级（共享基线可见）


def test_prompt_target_profile_excludes_other_members(family, db_session, grandma_allergy):
    """禁止多成员档案合并：爸爸的专属档案不出现在奶奶的对象上下文里"""
    dad = family["members"][1]
    db_session.add(Allergy(
        user_id=family["user"].id, member_id=dad.id,
        allergen_type=1, allergen_name="海鲜", severity_level=3,
    ))
    db_session.commit()
    prompt = build_member_context_prompt(db_session, family["user"].id, family["members"][0].id)
    assert "海鲜" not in prompt


def test_prompt_without_target_no_profile_dump(family, db_session, grandma_allergy):
    """未指定对象 → 只有称呼表，不倾倒全部成员档案（F9 按对象加载）"""
    prompt = build_member_context_prompt(db_session, family["user"].id)
    assert "花生" not in prompt  # 档案不随称呼表泄露给无关对话


def test_prompt_target_age_from_birth_year(family, db_session):
    """出生年 → 年龄摘要（老人线饮食建议常用口径）"""
    grandma = family["members"][0]
    grandma.birth_year = date.today().year - 75
    db_session.commit()
    prompt = build_member_context_prompt(db_session, family["user"].id, grandma.id)
    assert "75" in prompt
