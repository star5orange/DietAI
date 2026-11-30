"""T18 跨成员对话查询动作（V6 / 开发计划 2.3，PRD F10）。

覆盖开发计划示例三类问题：
- query_member_today：「我妈今天吃了什么」→ 对象今日饮食饮水汇总
- query_family_overview：「家里谁盐吃多了」→ 家庭成员当日对比，点名超标者
- query_member_week：「奶奶这周蛋白够吗」→ 对象本周口径 + 日均蛋白

验收规矩（开发计划 2.3 / §38）：
- 只加定义文件 + 在 definitions/__init__._MODULES 登记一行，不改 registry.py
- sessions=("human",)（ActionSpec 默认）：宠物会话不可见
- 回答标明对象，禁止含糊成「你今天」；数据按成员过滤（A9）
- 模型只输出称呼文本（member_calling），后端经 resolve 服务解析校验 member_id，
  防编造防串号；未登记称呼沿用上下文对象（不猜）
- 蛋白不立达标口径（无 target_protein 字段），只给数据交模型解读（4.3 口径一致性）
"""

import logging
from datetime import date, timedelta
from typing import Optional

from pydantic import BaseModel, Field

from agent.diet_deep_agent.actions.context import ActionContext
from agent.diet_deep_agent.actions.registry import ActionRegistry
from agent.diet_deep_agent.actions.spec import (
    ActionKind,
    ActionResult,
    ActionSpec,
    CardType,
)

logger = logging.getLogger(__name__)

# 钠每日上限（mg）：膳食指南成人口径，家庭概览"谁盐吃多了"的判断依据
SODIUM_DAILY_LIMIT_MG = 2000
CALORIE_OVER_BAND = 1.2  # 热量"吃多了"上限带：目标 ×1.2（与周报达标带同源）


class MemberCallingArgs(BaseModel):
    """跨成员查询公共入参：模型只输出称呼文本，member_id 由后端解析（§38）"""

    member_calling: Optional[str] = Field(
        default=None,
        description="用户提到的成员称呼（如「我妈」「奶奶」「爸爸」），原样填用户原话里的称呼；"
        "未提及成员时留空（默认查当前对象）",
    )


class FamilyOverviewArgs(BaseModel):
    """家庭概览入参"""

    metric: Optional[str] = Field(
        default="sodium",
        description="对比指标：sodium（盐/钠，默认）/ calories（热量）/ water（饮水）",
    )


def _resolve_target_member(db, ctx: ActionContext, calling: Optional[str]):
    """确定查询对象：称呼解析（校验归属）→ 上下文成员 → 账号本人。

    返回 (member_id, display_name)；display_name 为空 = 账号本人。
    """
    from shared.models.family_models import FamilyMember
    from shared.services.name_resolution_service import resolve_member_by_text

    if calling:
        text = str(calling).strip()
        if text:
            hit = resolve_member_by_text(db, ctx.user_id, text)
            if hit.get("resolved"):
                member = db.query(FamilyMember).filter(FamilyMember.id == hit["member_id"]).first()
                if member is not None:
                    return member.id, member.display_name
            # 未命中不猜：沿用上下文对象（与 C3「点名失败沿用当前成员」同口径）

    if ctx.member_id is not None:
        member = db.query(FamilyMember).filter(FamilyMember.id == ctx.member_id).first()
        if member is not None:
            return member.id, member.display_name
    return None, None  # 账号本人


def _member_today_row(db, user_id: int, member_id: Optional[int]) -> dict:
    """对象今日汇总（复用 T14 成员级汇总服务，口径与 App 今日拆分一致）"""
    from shared.services.member_summary_service import get_members_daily_summary

    summary = get_members_daily_summary(db, user_id, date.today())
    for row in summary["members"]:
        if row["member_id"] == member_id:
            return row
    # 成员行缺失（如该成员已停用）：给全零行，历史仍在家庭整体里
    return {
        "member_id": member_id, "display_name": None, "calories": 0, "protein": 0,
        "sodium": 0, "water_ml": 0, "target_calories": summary["members"][0]["target_calories"],
        "water_goal_ml": summary["members"][0]["water_goal_ml"],
    }


async def query_member_today(params: MemberCallingArgs, ctx: ActionContext) -> ActionResult:
    """「我妈今天吃了什么」：对象今日饮食饮水汇总（T18）"""
    spec_name = QUERY_MEMBER_TODAY_SPEC.name
    if ctx.user_id is None:
        return ActionResult.failure(spec_name, "缺少用户上下文（user_id），无法查询")
    if ctx.is_pet_session:
        return ActionResult.failure(spec_name, "当前是宠物会话，请使用宠物查询工具")

    from shared.models.database import SessionLocal
    from shared.models.food_models import FoodRecord

    db = SessionLocal()
    try:
        member_id, display_name = _resolve_target_member(db, ctx, params.member_calling)
        row = _member_today_row(db, ctx.user_id, member_id)
        # 今日饮食清单（A9：按对象过滤，标明对象）
        q = db.query(FoodRecord).filter(
            FoodRecord.user_id == ctx.user_id,
            FoodRecord.record_date == date.today(),
            FoodRecord.analysis_status == 3,
        )
        q = q.filter(
            FoodRecord.member_id == member_id if member_id is not None
            else FoodRecord.member_id.is_(None)
        )
        food_names = [r.food_name for r in q.order_by(FoodRecord.record_time.asc()).all() if r.food_name]
    except Exception as e:
        logger.exception("query_member_today 查询失败")
        return ActionResult.failure(spec_name, f"查询失败：{e}")
    finally:
        db.close()

    who = display_name or "你自己"
    message = (
        f"{who} 今天：热量 {row['calories']:g} kcal、蛋白 {row['protein']:g} g、"
        f"钠 {row['sodium']:g} mg，饮水 {row['water_ml']}ml"
        + (f"，吃了 {'、'.join(food_names[:6])}" if food_names else "，还没有饮食记录")
        + "。"
    )

    return ActionResult(
        ok=True,
        action=spec_name,
        card_type=CardType.DAILY_SUMMARY,
        message=message,
        data={
            "member_id": member_id,
            "display_name": display_name,
            "date": date.today().isoformat(),
            "calories": row["calories"],
            "protein": row["protein"],
            "sodium": row["sodium"],
            "water_ml": row["water_ml"],
            "target_calories": row["target_calories"],
            "water_goal_ml": row["water_goal_ml"],
            "food_names": food_names,
            # 回答必须标明对象，禁止含糊成「你今天」（开发计划 2.3）
            "subject": who,
        },
    )


async def query_family_overview(params: FamilyOverviewArgs, ctx: ActionContext) -> ActionResult:
    """「家里谁盐吃多了」：家庭成员当日对比，点名超标/不足者（T18）"""
    spec_name = QUERY_FAMILY_OVERVIEW_SPEC.name
    if ctx.user_id is None:
        return ActionResult.failure(spec_name, "缺少用户上下文（user_id），无法查询")
    if ctx.is_pet_session:
        return ActionResult.failure(spec_name, "当前是宠物会话，请使用宠物查询工具")

    metric = (params.metric or "sodium").strip().lower()
    if metric not in ("sodium", "calories", "water"):
        metric = "sodium"

    from shared.models.database import SessionLocal
    from shared.services.member_summary_service import get_members_daily_summary

    db = SessionLocal()
    try:
        summary = get_members_daily_summary(db, ctx.user_id, date.today())
    except Exception as e:
        logger.exception("query_family_overview 查询失败")
        return ActionResult.failure(spec_name, f"查询失败：{e}")
    finally:
        db.close()

    unit = {"sodium": "mg", "calories": "kcal", "water": "ml"}[metric]
    label = {"sodium": "钠", "calories": "热量", "water": "饮水"}[metric]
    members = []
    offenders = []
    for row in summary["members"]:
        value = row[metric if metric != "water" else "water_ml"]
        if metric == "sodium":
            target, over = SODIUM_DAILY_LIMIT_MG, value > SODIUM_DAILY_LIMIT_MG
        elif metric == "calories":
            target = row["target_calories"]
            over = value > target * CALORIE_OVER_BAND
        else:  # water：饮水不足方向
            target = row["water_goal_ml"]
            over = value < target
        entry = {
            "member_id": row["member_id"],
            "display_name": row["display_name"],
            "value": value,
            "target": target,
            "over_target": over,
        }
        members.append(entry)
        if over:
            direction = "不足" if metric == "water" else "超标"
            offenders.append(f"{row['display_name'] or '你自己'} {label}{direction}（{value:g}{unit}）")

    if offenders:
        message = f"今天{label}情况：{'；'.join(offenders)}。"
    else:
        message = f"今天家里每个人的{label}都在合理范围内。"

    return ActionResult(
        ok=True,
        action=spec_name,
        card_type=CardType.FAMILY_STATUS,
        message=message,
        data={
            "date": date.today().isoformat(),
            "metric": metric,
            "unit": unit,
            "members": members,
            "subject": "全家",
        },
    )


async def query_member_week(params: MemberCallingArgs, ctx: ActionContext) -> ActionResult:
    """「奶奶这周蛋白够吗」：对象本周口径 + 日均蛋白（只给数据，不立达标口径）"""
    spec_name = QUERY_MEMBER_WEEK_SPEC.name
    if ctx.user_id is None:
        return ActionResult.failure(spec_name, "缺少用户上下文（user_id），无法查询")
    if ctx.is_pet_session:
        return ActionResult.failure(spec_name, "当前是宠物会话，请使用宠物查询工具")

    from shared.models.database import SessionLocal
    from shared.models.food_models import FoodRecord, NutritionDetail
    from shared.services.member_summary_service import get_members_weekly_report

    db = SessionLocal()
    try:
        member_id, display_name = _resolve_target_member(db, ctx, params.member_calling)
        report = get_members_weekly_report(db, ctx.user_id)
        row = next(
            (r for r in report["members"] if r["member_id"] == member_id), None
        )
        # 本周日均蛋白（成员维度；口径与周报同源，蛋白无目标字段不判达标）
        today = date.today()
        monday = today - timedelta(days=today.weekday())
        q = (
            db.query(FoodRecord.id)
            .filter(
                FoodRecord.user_id == ctx.user_id,
                FoodRecord.record_date >= monday,
                FoodRecord.record_date <= today,
                FoodRecord.analysis_status == 3,
            )
        )
        q = q.filter(
            FoodRecord.member_id == member_id if member_id is not None
            else FoodRecord.member_id.is_(None)
        )
        food_ids = [r[0] for r in q.all()]
        protein_total = 0.0
        if food_ids:
            from sqlalchemy import func

            protein_total = float(
                db.query(func.coalesce(func.sum(NutritionDetail.protein), 0.0))
                .filter(NutritionDetail.food_record_id.in_(food_ids))
                .scalar()
                or 0.0
            )
    except Exception as e:
        logger.exception("query_member_week 查询失败")
        return ActionResult.failure(spec_name, f"查询失败：{e}")
    finally:
        db.close()

    who = display_name or "你自己"
    avg_protein = round(protein_total / 7, 1)
    message = (
        f"{who} 本周：日均热量 {row['avg_daily_calories']:g} kcal"
        f"（饮食达标 {row['calorie_goal_days']}/7 天），"
        f"饮水达标 {row['water_goal_days']}/7 天，日均蛋白 {avg_protein:g} g。"
    )
    if row["shortfalls"]:
        message += "不达标项：" + "；".join(row["shortfalls"]) + "。"

    return ActionResult(
        ok=True,
        action=spec_name,
        card_type=CardType.TEXT,
        message=message,
        data={
            "member_id": member_id,
            "display_name": display_name,
            "week_start": report["week_start"],
            "week_end": report["week_end"],
            "avg_daily_calories": row["avg_daily_calories"],
            "calorie_goal_days": row["calorie_goal_days"],
            "water_goal_days": row["water_goal_days"],
            "avg_daily_protein": avg_protein,
            "shortfalls": row["shortfalls"],
            "subject": who,
        },
    )


QUERY_MEMBER_TODAY_SPEC = ActionSpec(
    name="query_member_today",
    description="查询家庭某个成员今天的饮食与饮水汇总（跨成员对话）",
    kind=ActionKind.QUERY,
    args_schema=MemberCallingArgs,
    card_type=CardType.DAILY_SUMMARY,
    requires_confirmation=False,
    undoable=False,
    examples=["我妈今天吃了什么", "奶奶今天喝水够吗", "爸爸今天吃了多少"],
    notes="用户提到其他成员（我妈/奶奶/爸爸…）时把称呼原话填进 member_calling；"
    "未提及成员则留空查当前对象。回答必须点名对象，禁止含糊成「你今天」。",
)

QUERY_FAMILY_OVERVIEW_SPEC = ActionSpec(
    name="query_family_overview",
    description="对比家庭全部成员当日的某项指标，指出谁超标/不足（跨成员对话）",
    kind=ActionKind.QUERY,
    args_schema=FamilyOverviewArgs,
    card_type=CardType.FAMILY_STATUS,
    requires_confirmation=False,
    undoable=False,
    examples=["家里谁盐吃多了", "谁今天热量超标了", "家里谁水喝少了"],
    notes="metric 默认 sodium（盐/钠）；问热量填 calories、问饮水填 water。"
    "回答要点名具体成员。",
)

QUERY_MEMBER_WEEK_SPEC = ActionSpec(
    name="query_member_week",
    description="查询家庭某个成员本周的饮食饮水达标情况与日均营养（跨成员对话）",
    kind=ActionKind.QUERY,
    args_schema=MemberCallingArgs,
    card_type=CardType.TEXT,
    requires_confirmation=False,
    undoable=False,
    examples=["奶奶这周蛋白够吗", "我妈这周吃得多吗", "爸爸这周喝水怎么样"],
    notes="周口径查询；蛋白只给日均数据，够不够由你结合常识解读，不要编造达标线。",
)


def register(registry: ActionRegistry) -> None:
    """注册 T18 跨成员查询动作（V6 2.3）"""
    registry.register(QUERY_MEMBER_TODAY_SPEC, query_member_today)
    registry.register(QUERY_FAMILY_OVERVIEW_SPEC, query_family_overview)
    registry.register(QUERY_MEMBER_WEEK_SPEC, query_member_week)
