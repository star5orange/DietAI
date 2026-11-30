"""成员级汇总与周报服务 — V6（T14 / PRD F6）

职责：
- 今日汇总按成员拆分（member_id 分组聚合），家庭整体视图保留不替换
- 周报按成员拆分：达标天数 + "谁的哪项不达标"（shortfalls）
- 达标口径与 M4 周报一致：热量在目标 ±20%、饮水足量
- 聚合全部走 group by 批量查询（P95 ≤800ms），不逐成员查询

兼容语义（A8）：member_id 为空的记录 = 账号本人行；停用成员不进成员行
（不可新增归属），但其历史记录仍计入家庭整体（F1 历史保留）。
"""
import logging
from datetime import date, timedelta
from typing import Dict, List, Optional

from sqlalchemy import func
from sqlalchemy.orm import Session

from shared.models.food_models import FoodRecord, NutritionDetail
from shared.models.user_models import User, UserProfile
from shared.models.water_models import WaterIntakeRecord
from shared.models.family_models import FamilyMember

logger = logging.getLogger(__name__)

DEFAULT_TARGET_CALORIES = 2000
DEFAULT_WATER_GOAL_ML = 2000

CALORIE_TARGET_BAND = 0.2      # 热量达标带 ±20%（与 M4 weekly-report 同口径）
GOAL_DAYS_THRESHOLD = 4        # 达标天数 <4 判不达标（≥4 给成就，与 M4 一致）


def _load_targets(db: Session, home_user_id: int) -> Dict:
    profile = db.query(UserProfile).filter(UserProfile.user_id == home_user_id).first()
    return {
        "target_calories": (
            int(profile.target_calories) if profile and profile.target_calories
            else DEFAULT_TARGET_CALORIES
        ),
        "water_goal_ml": (
            int(profile.daily_water_goal) if profile and profile.daily_water_goal
            else DEFAULT_WATER_GOAL_ML
        ),
    }


def _member_rows(db: Session, home_user_id: int) -> List[Dict]:
    """本人行 + 启用成员行的基础信息（本人 = member_id None）"""
    user = db.query(User).filter(User.id == home_user_id).first()
    profile = db.query(UserProfile).filter(UserProfile.user_id == home_user_id).first()
    self_name = (profile.real_name if profile and profile.real_name else None) or (
        user.username if user else "本人"
    )

    rows = [{
        "member_id": None, "display_name": self_name, "member_type": None,
        "avatar": user.avatar_url if user else None, "is_self": True,
    }]
    members = (
        db.query(FamilyMember)
        .filter(
            FamilyMember.home_user_id == home_user_id,
            FamilyMember.is_active == True,  # noqa: E712
        )
        .order_by(FamilyMember.sort_order.asc(), FamilyMember.id.asc())
        .all()
    )
    rows.extend({
        "member_id": m.id, "display_name": m.display_name,
        "member_type": m.member_type, "avatar": m.avatar, "is_self": False,
    } for m in members)
    return rows


def _food_aggregate(db: Session, home_user_id: int, start: date, end: date, by_day: bool):
    """FoodRecord+NutritionDetail 聚合：member_id（可选按日分组）→ calories/protein/sodium"""
    query = (
        db.query(
            FoodRecord.member_id,
            *([FoodRecord.record_date] if by_day else []),
            func.coalesce(func.sum(NutritionDetail.calories), 0.0),
            func.coalesce(func.sum(NutritionDetail.protein), 0.0),
            func.coalesce(func.sum(NutritionDetail.sodium), 0.0),
        )
        .join(NutritionDetail, NutritionDetail.food_record_id == FoodRecord.id)
        .filter(
            FoodRecord.user_id == home_user_id,
            FoodRecord.record_date >= start,
            FoodRecord.record_date <= end,
        )
        .group_by(FoodRecord.member_id, *([FoodRecord.record_date] if by_day else []))
    )
    return query.all()


def _water_aggregate(db: Session, home_user_id: int, start: date, end: date, by_day: bool):
    """WaterIntakeRecord 聚合：member_id（可选按日分组）→ ml"""
    end_dt = datetime_at_end(end)
    day = func.date(WaterIntakeRecord.record_time)
    query = (
        db.query(
            WaterIntakeRecord.member_id,
            *([day] if by_day else []),
            func.coalesce(func.sum(WaterIntakeRecord.amount_ml), 0),
        )
        .filter(
            WaterIntakeRecord.user_id == home_user_id,
            WaterIntakeRecord.record_time >= start,
            WaterIntakeRecord.record_time < end_dt,
        )
        .group_by(WaterIntakeRecord.member_id, *([day] if by_day else []))
    )
    return query.all()


def datetime_at_end(day: date):
    from datetime import datetime as dt, time as dtime
    return dt.combine(day + timedelta(days=1), dtime.min)


def _empty_member_stats() -> Dict:
    return {"calories": 0.0, "protein": 0.0, "sodium": 0.0, "water_ml": 0}


def get_members_daily_summary(db: Session, home_user_id: int, day: Optional[date] = None) -> Dict:
    """今日汇总按成员拆分（PRD F6；家庭整体视图保留）"""
    day = day or date.today()
    targets = _load_targets(db, home_user_id)

    rows = _member_rows(db, home_user_id)
    stats = {r["member_id"]: _empty_member_stats() for r in rows}
    family_total = _empty_member_stats()

    for member_id, cal, protein, sodium in _food_aggregate(db, home_user_id, day, day, False):
        # 家庭整体计入全部记录（含停用成员的历史）；成员行只含启用成员与本人
        family_total["calories"] += float(cal)
        family_total["protein"] += float(protein)
        family_total["sodium"] += float(sodium)
        bucket = stats.get(member_id)
        if bucket is not None:
            bucket["calories"], bucket["protein"], bucket["sodium"] = float(cal), float(protein), float(sodium)

    for member_id, ml in _water_aggregate(db, home_user_id, day, day, False):
        family_total["water_ml"] += int(ml)
        bucket = stats.get(member_id)
        if bucket is not None:
            bucket["water_ml"] = int(ml)

    members = []
    for r in rows:
        s = stats[r["member_id"]]
        on_cal = (
            targets["target_calories"] * (1 - CALORIE_TARGET_BAND)
            <= s["calories"] <= targets["target_calories"] * (1 + CALORIE_TARGET_BAND)
        )
        members.append({
            **r,
            **{k: (round(v, 1) if isinstance(v, float) else v) for k, v in s.items()},
            "target_calories": targets["target_calories"],
            "water_goal_ml": targets["water_goal_ml"],
            "calorie_on_target": on_cal,
            "water_on_target": s["water_ml"] >= targets["water_goal_ml"],
        })

    return {
        "date": day.isoformat(),
        "members": members,
        "family": {
            "calories": round(family_total["calories"], 1),
            "protein": round(family_total["protein"], 1),
            "sodium": round(family_total["sodium"], 1),
            "water_ml": family_total["water_ml"],
        },
    }


def get_members_weekly_report(db: Session, home_user_id: int) -> Dict:
    """家庭周报按成员拆分（PRD F6：指出"谁的哪项指标不达标"）"""
    today = date.today()
    monday = today - timedelta(days=today.weekday())
    sunday = monday + timedelta(days=6)
    targets = _load_targets(db, home_user_id)

    rows = _member_rows(db, home_user_id)
    daily_cal: Dict = {}
    daily_water: Dict = {}
    week_totals: Dict = {}

    for member_id, _day, cal, _protein, _sodium in _food_aggregate(db, home_user_id, monday, sunday, True):
        daily_cal.setdefault(member_id, {})[_day] = float(cal)
        week_totals.setdefault(member_id, {"food": 0.0, "water": 0.0})
        week_totals[member_id]["food"] += float(cal)

    water_day_col = func.date(WaterIntakeRecord.record_time)
    for member_id, _day, ml in _water_aggregate(db, home_user_id, monday, sunday, True):
        key = _day if isinstance(_day, date) else date.fromisoformat(str(_day))
        daily_water.setdefault(member_id, {})[key] = int(ml)
        week_totals.setdefault(member_id, {"food": 0.0, "water": 0.0})
        week_totals[member_id]["water"] += int(ml)

    cal_low = targets["target_calories"] * (1 - CALORIE_TARGET_BAND)
    cal_high = targets["target_calories"] * (1 + CALORIE_TARGET_BAND)

    members = []
    family_food = family_water = 0.0
    for r in rows:
        mid = r["member_id"]
        cal_by_day = daily_cal.get(mid, {})
        water_by_day = daily_water.get(mid, {})

        calorie_goal_days = sum(
            1 for v in cal_by_day.values() if cal_low <= v <= cal_high
        )
        water_goal_days = sum(
            1 for v in water_by_day.values() if v >= targets["water_goal_ml"]
        )

        achievements = []
        shortfalls = []
        has_food = bool(cal_by_day)
        has_water = bool(water_by_day)
        if has_food:
            if calorie_goal_days >= GOAL_DAYS_THRESHOLD:
                achievements.append(f"🥗 饮食达标 {calorie_goal_days}/7 天")
            elif calorie_goal_days < GOAL_DAYS_THRESHOLD:
                shortfalls.append(f"热量仅 {calorie_goal_days}/7 天达标")
        if has_water:
            if water_goal_days >= GOAL_DAYS_THRESHOLD:
                achievements.append(f"💧 饮水达标 {water_goal_days}/7 天")
            elif water_goal_days < GOAL_DAYS_THRESHOLD:
                shortfalls.append(f"饮水仅 {water_goal_days}/7 天达标")

        total_food = week_totals.get(mid, {}).get("food", 0.0)
        total_water = week_totals.get(mid, {}).get("water", 0.0)
        family_food += total_food
        family_water += total_water

        members.append({
            **r,
            "avg_daily_calories": round(total_food / 7, 1),
            "total_water_ml": round(total_water, 1),
            "calorie_goal_days": calorie_goal_days,
            "water_goal_days": water_goal_days,
            "target_calories": targets["target_calories"],
            "water_goal_ml": targets["water_goal_ml"],
            "achievements": achievements,
            "shortfalls": shortfalls,
        })

    return {
        "week_start": monday.isoformat(),
        "week_end": sunday.isoformat(),
        "members": members,
        "family": {
            "total_calories": round(family_food, 1),
            "avg_daily_calories": round(family_food / 7, 1),
            "total_water_ml": round(family_water, 1),
            "avg_daily_water": round(family_water / 7, 1),
        },
    }
