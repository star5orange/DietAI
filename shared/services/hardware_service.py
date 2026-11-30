import logging
from sqlalchemy.orm import Session
from sqlalchemy import func
from shared.models.pet_models import HardwareQuickButton, OfflineSyncLog
from shared.models.water_models import WaterIntakeRecord
from shared.models.food_models import FoodRecord
from shared.models.user_models import UserProfile
from shared.models.schemas.water import WaterIntakeCreate
from shared.services.water_service import create_water_record
from datetime import datetime, date, timedelta
from typing import List, Optional

logger = logging.getLogger(__name__)

# Default quick button configuration
DEFAULT_BUTTONS = [
    {"index": 0, "type": "water", "label": "💧 饮水", "amount_ml": 250},
    {"index": 1, "type": "meal", "label": "🌅 早餐", "meal_type": "breakfast"},
    {"index": 2, "type": "meal", "label": "☀️ 午餐", "meal_type": "lunch"},
    {"index": 3, "type": "meal", "label": "🌙 晚餐", "meal_type": "dinner"},
    {"index": 4, "type": "food", "label": "🥚 鸡蛋", "food_name": "鸡蛋", "calories": 78, "protein": 6.3, "amount": 1},
    {"index": 5, "type": "food", "label": "🍚 米饭", "food_name": "米饭", "calories": 116, "protein": 2.6, "amount": 1},
]

# Personalized food suggestions based on crowd_tag
CROWD_FOOD_MAP = {
    "减脂": [
        {"label": "🥚 鸡蛋", "food_name": "鸡蛋", "calories": 78, "protein": 6.3, "amount": 1},
        {"label": "🥦 西兰花花", "food_name": "西兰花", "calories": 34, "protein": 2.8, "amount": 1},
        {"label": "🍗 鸡胸肉", "food_name": "鸡胸肉", "calories": 133, "protein": 25.0, "amount": 1},
    ],
    "健身": [
        {"label": "🥩 牛肉", "food_name": "牛肉", "calories": 250, "protein": 26.0, "amount": 1},
        {"label": "🍌 香蕉", "food_name": "香蕉", "calories": 89, "protein": 1.1, "amount": 1},
        {"label": "🥛 牛奶", "food_name": "牛奶", "calories": 42, "protein": 3.4, "amount": 1},
    ],
}

# 占位/无效食物名：PRD 5.3 要求「未知食物 / 识别失败」等占位内容入库归零，
# 这类记录一律不入库，交由 App 端走兜底（文字确认）后补记
PLACEHOLDER_FOOD_NAMES = {"未知食物", "未知", "未识别", "识别失败", "unknown", "待确认"}

def get_quick_buttons(db: Session, user_id: int) -> dict:
    """Get quick button config for hardware, auto-generate if not exists"""
    buttons = db.query(HardwareQuickButton).filter(
        HardwareQuickButton.user_id == user_id
    ).order_by(HardwareQuickButton.button_index).all()

    if not buttons:
        buttons = _generate_default_buttons(db, user_id)

    return {
        "user_id": user_id,
        "buttons": [
            {
                "index": b.button_index,
                "type": b.button_type,
                "label": b.label,
                "amount_ml": b.amount_ml,
                "meal_type": b.meal_type,
                "food_name": b.food_name,
                "calories": b.calories,
                "protein": float(b.protein) if b.protein else None,
                "amount": b.amount,
            }
            for b in buttons
        ]
    }

def _generate_default_buttons(db: Session, user_id: int) -> list:
    """Generate default quick buttons based on user profile"""
    profile = db.query(UserProfile).filter(UserProfile.user_id == user_id).first()
    crowd_tag = profile.crowd_tag if profile and profile.crowd_tag else None

    # Buttons 0-3 are always the same (water + 3 meals)
    buttons = []
    for i in range(4):
        d = DEFAULT_BUTTONS[i]
        btn = HardwareQuickButton(user_id=user_id, button_index=d["index"], button_type=d["type"], label=d["label"],
                                   amount_ml=d.get("amount_ml"), meal_type=d.get("meal_type"))
        buttons.append(btn)
        db.add(btn)

    # Buttons 4-5 are personalized
    custom_foods = CROWD_FOOD_MAP.get(crowd_tag, [
        {"label": "🥚 鸡蛋", "food_name": "鸡蛋", "calories": 78, "protein": 6.3, "amount": 1},
        {"label": "🍚 米饭", "food_name": "米饭", "calories": 116, "protein": 2.6, "amount": 1},
    ])

    for idx, food in enumerate(custom_foods[:2]):
        from decimal import Decimal
        btn = HardwareQuickButton(
            user_id=user_id, button_index=4 + idx, button_type="food", label=food["label"],
            food_name=food["food_name"], calories=food["calories"],
            protein=Decimal(str(food["protein"])), amount=food["amount"]
        )
        buttons.append(btn)
        db.add(btn)

    db.commit()
    for b in buttons:
        db.refresh(b)
    return buttons

# V6（C2）：late_sync 阈值——时间戳早于 7 天前仍落库，但置信度压低
LATE_SYNC_THRESHOLD_DAYS = 7
LATE_SYNC_MAX_CONFIDENCE = 0.30
REASSIGNED_DEFAULT_CONFIDENCE = 0.30


def _naive(dt: datetime) -> datetime:
    """统一成 naive 时间，避免 aware/naive 比较报错"""
    return dt.replace(tzinfo=None) if dt.tzinfo else dt


def _find_by_client_uuid(db: Session, user_id: int, client_uuid: str, record_type: str):
    """A3 幂等去重依据：client_uuid 唯一索引（m6_02），命中即视为已入库"""
    if not client_uuid:
        return None
    model = WaterIntakeRecord if record_type == "water" else FoodRecord
    return db.query(model).filter(
        model.user_id == user_id, model.client_uuid == client_uuid
    ).first()


def _resolve_member_for_sync(db: Session, user_id: int, record: dict, device) -> dict:
    """V6（C2）归属解析。返回 (member_id, attributed_by, confidence, status)。

    解析顺序（契约 C2/C4）：
    1. 显式 member_id：校验属于本家庭 → ok；串号 → rejected_member（不落库不回落）；
       停用 → 回落 default_member_id（无默认成员则本人），reassigned_default
    2. 无 member_id（旧固件）：时钟有锁定成员 → 锁定成员（device_bind）；
       否则归属本人（V5 存量语义，default）
    3. 时间戳超 7 天 → late_sync，置信度压至 ≤0.30
    """
    member_id = record.get("member_id")
    attributed_by = record.get("attributed_by")
    confidence = record.get("attribution_confidence")
    status = "ok"

    if member_id:
        from shared.services.family_member_service import (
            get_member_in_family, get_default_member_id,
        )

        member, reason = get_member_in_family(db, user_id, member_id)
        if reason == "not_in_family":
            return None, None, None, "rejected_member"
        if reason == "inactive":
            # 停用成员回落 default，不丢数据（契约 rejected vs reassigned 二分）
            member_id = get_default_member_id(db, user_id)
            attributed_by = "default"
            confidence = REASSIGNED_DEFAULT_CONFIDENCE
            status = "reassigned_default"
        else:
            attributed_by = attributed_by or "default"
            confidence = confidence if confidence is not None else 0.95
    else:
        if device is not None and getattr(device, "locked_member_id", None):
            # 旧固件时钟：按锁定成员归属（升级窗口期不落错人）
            member_id = device.locked_member_id
            attributed_by = "device_bind"
            confidence = 0.95
        else:
            member_id = None  # 归属账号本人
            attributed_by = attributed_by or "default"
            confidence = confidence if confidence is not None else 0.90

    timestamp_str = record.get("timestamp")
    if timestamp_str:
        ts = _naive(datetime.fromisoformat(timestamp_str.replace("Z", "+00:00")))
        if ts < datetime.now() - timedelta(days=LATE_SYNC_THRESHOLD_DAYS):
            status = "late_sync"
            confidence = min(confidence or 0.0, LATE_SYNC_MAX_CONFIDENCE)

    return member_id, attributed_by, confidence, status


def _maybe_update_device_current_member(db: Session, device, record: dict, user_id: int) -> None:
    """C4 方向一：设备在记录里顺带上报 current_member_id → 云端权威值更新（best-effort）"""
    current_member_id = record.get("current_member_id")
    if device is None or current_member_id is None:
        return
    from shared.services.family_member_service import (
        get_member_in_family, bump_member_version,
    )

    member, _ = get_member_in_family(db, user_id, current_member_id)
    if member is not None and device.current_member_id != current_member_id:
        device.current_member_id = current_member_id
        # C1 版本覆盖 current/locked 变化，设备下次拉成员列表能感知
        bump_member_version(device.home_user_id or device.user_id)


def sync_offline_records(db: Session, user_id: int, records: List[dict], device=None) -> dict:
    """Sync offline records from hardware device（契约 C2：归属五件套 + 幂等去重 + 状态机）

    返回 {"synced", "failed", "results": [...], "details": [...]}（C5 双字段过渡期）。
    """
    synced = 0
    failed = 0
    details = []
    # C5/T26：成功落库候选（今天落库的最新 1 条生成语音反馈）
    feedback_candidates = []

    for record in records:
        try:
            record_type = record.get("type")
            timestamp_str = record.get("timestamp")
            timestamp = datetime.fromisoformat(timestamp_str.replace("Z", "+00:00")) if timestamp_str else datetime.now()
            client_uuid = record.get("client_uuid")
            device_id = record.get("device_id") or (device.device_key if device is not None else None)

            if record_type not in ("water", "food"):
                failed += 1
                details.append({"type": record_type, "status": "unknown_type"})
                continue

            # A3 幂等：同 client_uuid 已入库 → duplicate（静默去重，视为成功）
            if client_uuid and _find_by_client_uuid(db, user_id, client_uuid, record_type):
                details.append({"type": record_type, "status": "duplicate", "client_uuid": client_uuid})
                synced += 1
                continue

            member_id, attributed_by, confidence, status = _resolve_member_for_sync(
                db, user_id, record, device
            )
            if status == "rejected_member":
                # 安全红线：串号成员不落库、绝不回落
                failed += 1
                details.append({
                    "type": record_type, "status": "rejected_member",
                    "member_id": record.get("member_id"),
                    "message": "成员不属于本家庭，记录已拒绝",
                })
                continue

            _maybe_update_device_current_member(db, device, record, user_id)

            if record_type == "water":
                amount_ml = record.get("amount_ml", 250)
                water_record = WaterIntakeRecord(
                    user_id=user_id,
                    amount_ml=amount_ml,
                    record_time=timestamp,
                    drink_type="水",
                    member_id=member_id,
                    attributed_by=attributed_by,
                    attribution_confidence=confidence,
                    device_id=device_id,
                    client_uuid=client_uuid,
                )
                db.add(water_record)
                db.flush()

                from shared.services.water_service import _recalc_daily_water

                record_date = timestamp.date() if hasattr(timestamp, "date") else date.today()
                _recalc_daily_water(db, user_id, record_date)
                db.commit()

                synced += 1
                details.append({
                    "type": "water", "status": status, "record_id": water_record.id,
                    "member_id": member_id,
                })
                feedback_candidates.append({
                    "entry": details[-1], "ts": _naive(timestamp),
                    "member_id": member_id, "desc": f"饮水{amount_ml}ml",
                })

            elif record_type == "food":
                food_name = (record.get("food_name") or "").strip()
                # PRD 5.3：识别失败必须走兜底（文字确认），不得以占位内容落库
                if not food_name or food_name in PLACEHOLDER_FOOD_NAMES:
                    failed += 1
                    details.append({
                        "type": "food",
                        "status": "needs_confirmation",
                        "message": "未识别到食物名称，未入库；请在记录页确认后补记",
                    })
                    continue

                meal_type = record.get("meal_type", 1)
                device_calories = float(record.get("calories") or 0)
                device_protein = float(record.get("protein") or 0)

                food_record = FoodRecord(
                    user_id=user_id,
                    record_date=timestamp.date() if hasattr(timestamp, 'date') else date.today(),
                    record_time=timestamp,
                    meal_type=meal_type,
                    food_name=food_name,
                    recording_method=1,
                    analysis_status=1,
                    from_source="hardware",
                    member_id=member_id,
                    attributed_by=attributed_by,
                    attribution_confidence=confidence,
                    device_id=device_id,
                    client_uuid=client_uuid,
                )
                db.add(food_record)
                db.flush()

                from shared.models.food_models import NutritionDetail

                if device_calories > 0:
                    # 硬件按钮自带的默认值即老人线「默认值记录 + 事后可改」（PRD 4.3/D5），
                    # 只在设备确实给了非零营养时写入，避免把 0 值当"已分析"落库（PRD 5.3）
                    db.add(NutritionDetail(
                        food_record_id=food_record.id,
                        calories=device_calories,
                        protein=device_protein,
                        confidence_score=0.60,
                        analysis_method="hardware_device",
                    ))
                    food_record.analysis_status = 3
                else:
                    # 设备未给营养 → 用与对话/页面同一条匹配链路补（口径统一）
                    from shared.services.food_matching import match_food

                    matched = match_food(db, food_name)
                    if matched:
                        portion_g = matched.get("portion_grams") or 100
                        ratio = portion_g / 100.0
                        per_100g = matched["per_100g"]
                        db.add(NutritionDetail(
                            food_record_id=food_record.id,
                            calories=round(per_100g["calories"] * ratio, 2),
                            protein=round(per_100g["protein"] * ratio, 2),
                            fat=round(per_100g["fat"] * ratio, 2),
                            carbohydrates=round(per_100g["carbohydrates"] * ratio, 2),
                            dietary_fiber=round(per_100g["dietary_fiber"] * ratio, 2),
                            sodium=round(per_100g["sodium"] * ratio, 2),
                            confidence_score=0.80,
                            analysis_method="food_database",
                        ))
                        food_record.analysis_status = 3
                    # 未命中 → 保持 analysis_status=1 待分析，不写占位营养

                db.commit()

                # 记录落库即计入当日汇总（与对话/页面链路口径一致）
                try:
                    from agent.diet_deep_agent.actions.definitions.record_food import (
                        refresh_daily_summary,
                    )

                    refresh_daily_summary(db, user_id, food_record.record_date)
                except Exception as e:
                    logger.warning(f"硬件记录重算当日汇总失败（非致命）: {e}")

                synced += 1
                details.append({
                    "type": "food", "status": status, "record_id": food_record.id,
                    "member_id": member_id, "food_name": food_name,
                })
                feedback_candidates.append({
                    "entry": details[-1], "ts": _naive(timestamp),
                    "member_id": member_id, "desc": food_name,
                })
        except Exception as e:
            logger.error(f"Failed to sync record: {e}")
            failed += 1
            details.append({"type": record.get("type", "unknown"), "status": "error", "error": str(e)})

    # C5/T26：挂 member_name（逐条）与 feedback（仅今天落库的最新 1 条，失败宁缺勿滥）
    try:
        from shared.services.feedback_service import attach_sync_feedback

        attach_sync_feedback(db, user_id, details, feedback_candidates)
    except Exception as e:
        logger.warning(f"反馈挂载失败（不阻塞落库）: {e}")

    # Log sync
    log = OfflineSyncLog(
        user_id=user_id, target_type="human",
        sync_type="batch", payload={"synced": synced, "failed": failed, "details": details}
    )
    db.add(log)
    db.commit()

    # C5：逐条结果统一 results 字段；过渡期保留 details 双字段
    return {"synced": synced, "failed": failed, "results": details, "details": details}


# ============================================================
# M3: 真实宠物硬件同步
# ============================================================

def sync_pet_feeding(db: Session, data: dict) -> dict:
    """硬件投粮后同步：写入宠物饮食记录并更新每日汇总"""
    from shared.models.pet_models import PetFeedingRecord
    from datetime import datetime

    record = PetFeedingRecord(
        pet_id=data["pet_id"],
        food_name=data.get("food_name", "未知食物"),
        amount_grams=data.get("amount_grams"),
        calories=data.get("calories"),
        protein=data.get("protein"),
        fat=data.get("fat"),
        carbs=data.get("carbs"),
        record_time=datetime.fromisoformat(data["timestamp"]) if data.get("timestamp") else datetime.utcnow(),
        from_source="hardware",
    )
    db.add(record)
    db.flush()

    # 更新每日汇总
    try:
        from shared.services.real_pet_service import _upsert_pet_daily_summary
        _upsert_pet_daily_summary(db, data["pet_id"], record.record_time.date())
    except Exception:
        pass

    db.commit()
    db.refresh(record)
    return {"id": record.id, "type": "feeding", "status": "ok"}


def sync_pet_water(db: Session, data: dict) -> dict:
    """硬件放水后同步：写入宠物饮水记录并更新每日汇总"""
    from shared.models.pet_models import PetWaterRecord
    from datetime import datetime

    record = PetWaterRecord(
        pet_id=data["pet_id"],
        amount_ml=data.get("amount_ml", 0),
        record_time=datetime.fromisoformat(data["timestamp"]) if data.get("timestamp") else datetime.utcnow(),
        from_source="hardware",
    )
    db.add(record)
    db.flush()

    try:
        from shared.services.real_pet_service import _upsert_pet_daily_summary
        _upsert_pet_daily_summary(db, data["pet_id"], record.record_time.date())
    except Exception:
        pass

    db.commit()
    db.refresh(record)
    return {"id": record.id, "type": "water", "status": "ok"}


def get_pet_quick_buttons(db: Session, user_id: int) -> dict:
    """获取宠物专用快捷按钮"""
    from shared.models.pet_models import PetProfile, HardwareQuickButton
    pets = db.query(PetProfile).filter(
        PetProfile.user_id == user_id, PetProfile.is_active.is_(True)
    ).all()
    buttons = db.query(HardwareQuickButton).filter(
        HardwareQuickButton.user_id == user_id,
        HardwareQuickButton.pet_id.isnot(None)
    ).order_by(HardwareQuickButton.button_index).all()

    return {
        "user_id": user_id,
        "pets": [{"id": p.id, "name": p.name, "species": p.species} for p in pets],
        "buttons": [{
            "button_index": b.button_index, "button_type": b.button_type,
            "label": b.label, "pet_id": b.pet_id,
            "food_name": b.food_name, "calories": float(b.calories) if b.calories else None,
        } for b in buttons],
    }


def get_pet_feeding_plan_for_hardware(db: Session, pet_id: int) -> dict:
    """硬件查询当日喂食计划"""
    from shared.services.real_pet_service import get_feeding_plan, get_pet
    pet = get_pet(db, pet_id, None)  # 硬件调用不走用户验证
    if not pet:
        return {"error": "宠物不存在"}
    return get_feeding_plan(db, pet_id, pet.user_id)
