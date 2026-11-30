import logging
from sqlalchemy.orm import Session
from sqlalchemy import func
from shared.models.water_models import WaterIntakeRecord
from shared.models.user_models import UserProfile
from shared.models.food_models import DailyNutritionSummary
from shared.models.fasting_models import FastingPlan
from shared.models.schemas.water import WaterIntakeCreate
from datetime import date, datetime, timedelta
from typing import List, Optional

logger = logging.getLogger(__name__)


def create_water_record(db: Session, user_id: int,
                        record: WaterIntakeCreate) -> WaterIntakeRecord:
    """创建喝水记录，并同步更新每日营养汇总中的饮水量"""
    db_record = WaterIntakeRecord(user_id=user_id, **record.model_dump())
    db.add(db_record)
    # 先 flush 确保记录写入
    db.flush()

    # 同步到每日营养汇总
    record_date = record.record_time.date() if isinstance(record.record_time, datetime) else date.today()
    _recalc_daily_water(db, user_id, record_date)

    db.commit()
    db.refresh(db_record)

    # Milestone 2: 触发宠物状态更新
    try:
        from shared.services.pet_service import update_pet_status_on_record
        update_pet_status_on_record(db, user_id)
    except Exception as e:
        logger.warning(f"宠物状态更新失败 (非致命): {e}")

    return db_record


def get_water_records(
    db: Session, user_id: int,
    start_date: Optional[date] = None, end_date: Optional[date] = None,
    skip: int = 0, limit: int = 20,
    member_id: Optional[int] = None,
    device_id: Optional[int] = None,
) -> List[WaterIntakeRecord]:
    """查询喝水记录。

    member_id（1.6 读路径补齐）：None=不过滤（现状）；0=本人（member_id 为空）；
    >0=指定成员。归属校验在 router 层完成。
    device_id（3.3 T25 溯源）：None=不过滤；>0=只返回该设备上报的记录。
    """
    query = db.query(WaterIntakeRecord).filter(WaterIntakeRecord.user_id == user_id)
    if start_date:
        query = query.filter(func.date(WaterIntakeRecord.record_time) >= start_date)
    if end_date:
        query = query.filter(func.date(WaterIntakeRecord.record_time) <= end_date)
    if member_id is not None:
        if member_id == 0:
            query = query.filter(WaterIntakeRecord.member_id.is_(None))
        else:
            query = query.filter(WaterIntakeRecord.member_id == member_id)
    if device_id is not None:
        query = query.filter(WaterIntakeRecord.device_id == device_id)
    return query.order_by(WaterIntakeRecord.record_time.desc(), WaterIntakeRecord.id.desc())\
                .offset(skip).limit(limit).all()


def _get_daily_water_goal(db: Session, user_id: int, target_date: date, base_goal: int) -> int:
    """断食日自动提升饮水目标：5:2 / basic_fasting 断食日建议 ≥2500ml（用户手动设置更高则保留）"""
    try:
        plan = db.query(FastingPlan).filter(
            FastingPlan.user_id == user_id,
            FastingPlan.status.in_(["active", "paused"])
        ).first()
        if plan and plan.plan_type in ("5_2", "basic_fasting"):
            fasting_days = plan.fasting_days or []
            if target_date.isoweekday() in fasting_days:
                return max(base_goal, 2500)
    except Exception as e:
        logger.warning(f"断食饮水目标调整失败: {e}")
    return base_goal


def get_daily_water_summary(db: Session, user_id: int,
                            target_date: Optional[date] = None,
                            member_id: Optional[int] = None) -> dict:
    """获取指定日期的喝水汇总。

    member_id（1.6 读路径补齐）：None=不过滤（现状）；0=本人；>0=指定成员。
    """
    if target_date is None:
        target_date = date.today()
    profile = db.query(UserProfile).filter(UserProfile.user_id == user_id).first()
    base_goal = (profile.daily_water_goal or 2000) if profile else 2000
    daily_goal = _get_daily_water_goal(db, user_id, target_date, base_goal)

    records = db.query(WaterIntakeRecord).filter(
        WaterIntakeRecord.user_id == user_id,
        func.date(WaterIntakeRecord.record_time) == target_date
    )
    if member_id is not None:
        if member_id == 0:
            records = records.filter(WaterIntakeRecord.member_id.is_(None))
        else:
            records = records.filter(WaterIntakeRecord.member_id == member_id)
    records = records.all()

    total_ml = sum(r.amount_ml for r in records)
    return {
        "date": target_date,
        "total_intake_ml": total_ml,
        "daily_goal_ml": daily_goal,
        "completion_rate": round(min(total_ml / daily_goal, 1.0), 2) if daily_goal > 0 else 0.0,
        "records_count": len(records),
        "records": records
    }


def get_water_statistics(db: Session, user_id: int, period: str = "7d") -> dict:
    """获取喝水统计"""
    days = int(period.replace("d", ""))
    start_date = date.today() - timedelta(days=days - 1)
    profile = db.query(UserProfile).filter(UserProfile.user_id == user_id).first()
    daily_goal = profile.daily_water_goal if profile else 2000

    records = db.query(WaterIntakeRecord).filter(
        WaterIntakeRecord.user_id == user_id,
        func.date(WaterIntakeRecord.record_time) >= start_date
    ).all()

    daily_data = {}
    for r in records:
        key = str(r.record_time.date())
        if key not in daily_data:
            daily_data[key] = 0
        daily_data[key] += r.amount_ml

    goal_met_days = sum(1 for v in daily_data.values() if v >= daily_goal)
    total_days = days
    total_intake = sum(daily_data.values())

    return {
        "period": period,
        "total_days": total_days,
        "goal_met_days": goal_met_days,
        "compliance_rate": round(goal_met_days / total_days, 2) if total_days else 0,
        "average_daily_ml": round(total_intake / total_days, 2) if total_days else 0,
        "daily_data": daily_data
    }


# ==================== 内部辅助 ====================


def _recalc_daily_water(db: Session, user_id: int, record_date: date):
    """重新计算并更新指定日期的饮水量汇总。

    基于 water_intake_records 表全量求和，而非逐个加减，保证数据一致性。
    使用 SELECT ... FOR UPDATE 防竞态条件。
    如果当天无汇总记录，自动创建。
    """
    # 1. 计算当天总饮水量 (ml)，转换为升 (L)
    total_ml = db.query(func.coalesce(func.sum(WaterIntakeRecord.amount_ml), 0)).filter(
        WaterIntakeRecord.user_id == user_id,
        func.date(WaterIntakeRecord.record_time) == record_date
    ).scalar()

    total_liters = round(float(total_ml) / 1000.0, 2)

    # 2. 获取或创建每日营养汇总行（带行锁防竞态）
    summary = db.query(DailyNutritionSummary).filter(
        DailyNutritionSummary.user_id == user_id,
        DailyNutritionSummary.summary_date == record_date
    ).with_for_update().first()

    if summary:
        summary.water_intake = total_liters
    else:
        # 自动创建
        summary = DailyNutritionSummary(
            user_id=user_id,
            summary_date=record_date,
            water_intake=total_liters,
            total_calories=0,
            total_protein=0,
            total_fat=0,
            total_carbohydrates=0,
            total_fiber=0,
            total_sodium=0,
            exercise_calories=0,
            meal_count=0,
        )
        db.add(summary)

    # 清除缓存，确保下次请求返回最新数据
    try:
        from shared.config.redis_config import cache_service
        cache_service.redis.delete(f"nutrition:daily:{user_id}:{record_date}")
    except Exception:
        pass

    logger.debug(
        f"Recalculated daily water: user={user_id}, "
        f"date={record_date}, total={total_liters}L ({total_ml}ml)"
    )
