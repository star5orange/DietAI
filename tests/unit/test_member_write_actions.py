# -*- coding: utf-8 -*-
"""2.6 存量写动作补 member 测试（record_water / record_food）

验收规矩（开发计划 2.6）：
- 落库带 ctx.member_id（点名成员 / 空=账号本人）
- 确认卡凭证携带同一 member_id：确认卡与落库用同一套归属（§59 教训）
- 结果消息点名对象（A9：换人内容不同）
- 动作自建 SessionLocal 被monkeypatch 到测试连接，不碰开发库
"""
import pytest
from sqlalchemy.orm import sessionmaker

from agent.diet_deep_agent.actions.context import ActionContext
from agent.diet_deep_agent.actions.definitions.record_food import record_food
from agent.diet_deep_agent.actions.definitions.record_food import RecordFoodArgs
from agent.diet_deep_agent.actions.definitions.record_water import RecordWaterArgs, record_water
from shared.models.food_models import FoodRecord
from shared.models.water_models import WaterIntakeRecord

import shared.models.database as database_module


@pytest.fixture
def action_db(monkeypatch, db_session):
    """把动作内自建的 SessionLocal 指到测试连接（同一事务，可见性一致）"""
    sm = sessionmaker(bind=db_session.bind, join_transaction_mode="create_savepoint")
    monkeypatch.setattr(database_module, "SessionLocal", sm)
    # 确认凭证走内存降级（不污染开发 Redis）
    import agent.diet_deep_agent.actions.pending_store as pending_store

    async def _no_redis():
        return None

    monkeypatch.setattr(pending_store, "_get_redis", _no_redis)
    monkeypatch.setattr(pending_store, "_memory_store", {})
    return db_session


@pytest.fixture
def member_ctx(family):
    """点名奶奶的动作上下文"""
    grandma = family["members"][0]
    return ActionContext(user_id=family["user"].id, member_id=grandma.id), grandma


# ------------------------------------------------------------
# 落库归属
# ------------------------------------------------------------

@pytest.mark.asyncio
async def test_record_water_member_attribution(family, action_db, member_ctx):
    """点名"给奶奶记"：ctx.member_id=奶奶 → 饮水记录落奶奶名下"""
    ctx, grandma = member_ctx
    result = await record_water(
        RecordWaterArgs(amount_ml=250, explicit_request=True), ctx
    )
    assert result.ok
    rec = (
        action_db.query(WaterIntakeRecord)
        .filter(WaterIntakeRecord.user_id == family["user"].id)
        .order_by(WaterIntakeRecord.id.desc())
        .first()
    )
    assert rec.member_id == grandma.id
    assert "奶奶" in result.message  # A9：结果消息点名对象


@pytest.mark.asyncio
async def test_record_water_no_member_null(family, action_db):
    """未点名：member_id 空 → 落账号本人（member_id=None）"""
    ctx = ActionContext(user_id=family["user"].id)
    result = await record_water(RecordWaterArgs(amount_ml=200, explicit_request=True), ctx)
    assert result.ok
    rec = (
        action_db.query(WaterIntakeRecord)
        .filter(WaterIntakeRecord.user_id == family["user"].id)
        .order_by(WaterIntakeRecord.id.desc())
        .first()
    )
    assert rec.member_id is None


@pytest.mark.asyncio
async def test_record_food_member_attribution(family, action_db, member_ctx):
    """点名记录饮食：FoodRecord 落奶奶名下（库未命中走 AI 估算热量路径）"""
    ctx, grandma = member_ctx
    result = await record_food(
        RecordFoodArgs(food_name="神秘菜", estimated_calories=150, explicit_request=True),
        ctx,
    )
    assert result.ok
    rec = (
        action_db.query(FoodRecord)
        .filter(FoodRecord.user_id == family["user"].id)
        .order_by(FoodRecord.id.desc())
        .first()
    )
    assert rec.member_id == grandma.id
    assert "奶奶" in result.message


# ------------------------------------------------------------
# 确认卡与落库同一套归属（§59）
# ------------------------------------------------------------

@pytest.mark.asyncio
async def test_confirm_card_carries_member(family, action_db, member_ctx):
    """叙述性提及的确认卡：凭证 params 带 member_id，确认执行落同一成员"""
    from agent.diet_deep_agent.actions.pending_store import consume_confirm

    ctx, grandma = member_ctx
    result = await record_water(
        RecordWaterArgs(amount_text="一杯", explicit_request=False), ctx
    )
    assert result.ok
    token = result.data.get("confirm_token")
    assert token, "确认卡应携带凭证"
    entry = await consume_confirm(token, family["user"].id)
    assert entry is not None
    params = entry.calls[0]["params"]
    assert params.get("member_id") == grandma.id
    # 阶段出口：确认卡显示对象正确（卡片 data 带成员名，前端直读）
    assert result.data.get("member_name") == "奶奶"


@pytest.mark.asyncio
async def test_confirm_card_no_member_omits(family, action_db):
    """未点名的确认卡：member_id 为 None 也写进凭证（确认后落本人）"""
    from agent.diet_deep_agent.actions.pending_store import consume_confirm

    ctx = ActionContext(user_id=family["user"].id)
    result = await record_water(RecordWaterArgs(amount_text="一杯", explicit_request=False), ctx)
    token = result.data.get("confirm_token")
    entry = await consume_confirm(token, family["user"].id)
    assert entry.calls[0]["params"].get("member_id") is None


# ------------------------------------------------------------
# 宠物会话免疫（既有行为不回退）
# ------------------------------------------------------------

@pytest.mark.asyncio
async def test_pet_session_still_rejected(family, action_db):
    """宠物会话调用人类写动作 → 拒绝（D18 全链路免疫不回退）"""
    ctx = ActionContext(user_id=family["user"].id, is_pet_session=True, member_id=None)
    result = await record_water(RecordWaterArgs(amount_ml=250, explicit_request=True), ctx)
    assert not result.ok
