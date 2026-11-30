# -*- coding: utf-8 -*-
"""2.3 T18 跨成员对话查询动作测试（"我妈今天吃了什么" / "家里谁盐吃多了" / "奶奶这周蛋白够吗"）

验收规矩（开发计划 2.3）：
- 只加 actions/definitions 新文件 + register，不改 registry.py
- sessions=("human",)：宠物会话不可见
- 回答标明对象，禁止含糊成"你今天"
- 数据按成员过滤（A9：换人内容不同）；member_calling 未登记称呼 → 沿用上下文对象（不猜）
"""
import uuid
from datetime import date, datetime, timedelta
from decimal import Decimal

import pytest
from sqlalchemy.orm import sessionmaker

import shared.models.database as database_module
from agent.diet_deep_agent.actions.context import ActionContext
from agent.diet_deep_agent.actions.definitions.query_member_context import (
    QUERY_FAMILY_OVERVIEW_SPEC, QUERY_MEMBER_TODAY_SPEC, QUERY_MEMBER_WEEK_SPEC,
    query_family_overview, query_member_today, query_member_week,
)
from shared.models.food_models import FoodRecord, NutritionDetail
from shared.models.water_models import WaterIntakeRecord


@pytest.fixture
def action_db(monkeypatch, db_session):
    sm = sessionmaker(bind=db_session.bind, join_transaction_mode="create_savepoint")
    monkeypatch.setattr(database_module, "SessionLocal", sm)
    return db_session


def _add_food(db, user_id, member_id, day, calories, protein=0.0, sodium=0.0, name="测试菜"):
    rec = FoodRecord(
        user_id=user_id, record_date=day, record_time=datetime.combine(day, datetime.min.time()),
        meal_type=1, food_name=name, recording_method=1, analysis_status=3,
        member_id=member_id, client_uuid=str(uuid.uuid4()),
    )
    db.add(rec)
    db.flush()
    db.add(NutritionDetail(
        food_record_id=rec.id, calories=Decimal(str(calories)),
        protein=Decimal(str(protein)), sodium=Decimal(str(sodium)),
        confidence_score=0.8, analysis_method="food_database",
    ))
    db.commit()
    return rec


@pytest.fixture
def ctx_and_ids(family):
    ctx = ActionContext(user_id=family["user"].id, member_id=family["members"][0].id)
    ids = {name: m.id for name, m in zip(["奶奶", "爸爸", "小宝"], family["members"])}
    return ctx, ids, family["user"].id


# ------------------------------------------------------------
# 成员今日查询（"我妈今天吃了什么"）
# ------------------------------------------------------------

@pytest.mark.asyncio
async def test_query_member_today_names_object(action_db, ctx_and_ids):
    """今日查询：消息点名对象 + 数值为该成员当日数据"""
    ctx, ids, user_id = ctx_and_ids
    today = date.today()
    _add_food(action_db, user_id, ids["奶奶"], today, 500, protein=30, sodium=2000, name="红烧肉")

    result = await query_member_today(type("A", (), {"member_calling": None})(), ctx)
    assert result.ok
    assert "奶奶" in result.message
    assert result.data["calories"] == 500
    assert result.data["protein"] == 30
    assert result.data["member_id"] == ids["奶奶"]


@pytest.mark.asyncio
async def test_query_member_today_calling_switches_object(action_db, ctx_and_ids):
    """"我爸今天吃了什么"：member_calling 解析到爸爸 → 查爸爸数据（不合并）"""
    ctx, ids, user_id = ctx_and_ids
    today = date.today()
    _add_food(action_db, user_id, ids["奶奶"], today, 500)
    _add_food(action_db, user_id, ids["爸爸"], today, 900, protein=50)

    result = await query_member_today(type("A", (), {"member_calling": "爸爸"})(), ctx)
    assert result.data["calories"] == 900
    assert result.data["member_id"] == ids["爸爸"]


@pytest.mark.asyncio
async def test_query_member_today_unknown_calling_falls_back(action_db, ctx_and_ids):
    """未登记称呼 → 沿用上下文对象（不猜，不报错）"""
    ctx, ids, user_id = ctx_and_ids
    today = date.today()
    _add_food(action_db, user_id, ids["奶奶"], today, 500)

    result = await query_member_today(type("A", (), {"member_calling": "校长"})(), ctx)
    assert result.ok
    assert result.data["member_id"] == ids["奶奶"]


@pytest.mark.asyncio
async def test_query_member_today_data_isolated(action_db, ctx_and_ids):
    """A9：成员数据隔离——爸爸的记录不出现在奶奶的查询里"""
    ctx, ids, user_id = ctx_and_ids
    today = date.today()
    _add_food(action_db, user_id, ids["爸爸"], today, 900)

    result = await query_member_today(type("A", (), {"member_calling": None})(), ctx)
    assert result.data["calories"] == 0
    assert result.data["food_names"] == []


# ------------------------------------------------------------
# 家庭概览（"家里谁盐吃多了"）
# ------------------------------------------------------------

@pytest.mark.asyncio
async def test_query_family_overview_points_out_offender(action_db, ctx_and_ids):
    """概览按成员对比：钠最高的成员被点名 + 标记超标"""
    ctx, ids, user_id = ctx_and_ids
    today = date.today()
    _add_food(action_db, user_id, ids["奶奶"], today, 500, sodium=2000)   # 阈值内
    _add_food(action_db, user_id, ids["爸爸"], today, 900, sodium=8000)   # 超标

    result = await query_family_overview(type("A", (), {"metric": "sodium"})(), ctx)
    assert result.ok
    assert "爸爸" in result.message
    rows = {r["display_name"]: r for r in result.data["members"]}
    assert rows["爸爸"]["over_target"] is True
    assert rows["奶奶"]["over_target"] is False


@pytest.mark.asyncio
async def test_query_family_overview_spec_human_only():
    """宠物会话不可见（sessions=("human",)，开发计划 2.3 硬性要求）"""
    assert QUERY_FAMILY_OVERVIEW_SPEC.sessions == ("human",)
    assert QUERY_MEMBER_TODAY_SPEC.sessions == ("human",)
    assert QUERY_MEMBER_WEEK_SPEC.sessions == ("human",)


# ------------------------------------------------------------
# 成员周查询（"奶奶这周蛋白够吗"）
# ------------------------------------------------------------

@pytest.mark.asyncio
async def test_query_member_week_protein_avg(action_db, ctx_and_ids):
    """周查询：本周日均蛋白 + 点名对象；蛋白不立达标口径，只给数据"""
    ctx, ids, user_id = ctx_and_ids
    monday = date.today() - timedelta(days=date.today().weekday())
    _add_food(action_db, user_id, ids["奶奶"], monday, 1000, protein=40)
    _add_food(action_db, user_id, ids["奶奶"], monday + timedelta(days=1), 1000, protein=60)

    result = await query_member_week(type("A", (), {"member_calling": None})(), ctx)
    assert result.ok
    assert "奶奶" in result.message
    assert result.data["avg_daily_protein"] == pytest.approx(100 / 7, rel=0.01)
    assert result.data["member_id"] == ids["奶奶"]
