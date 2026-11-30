"""设备绑定服务 — 配对码生成、验证、device_token 颁发"""
import random
import logging
from datetime import datetime, timedelta
from typing import Optional, Tuple

from sqlalchemy.orm import Session
from jose import jwt

from shared.models.device_models import Device
from shared.models.user_models import User
from shared.utils.auth import AuthService

logger = logging.getLogger(__name__)

# 配对码有效期
PAIRING_CODE_TTL = timedelta(minutes=5)
# device_token 有效期 (365天)
DEVICE_TOKEN_EXPIRE_DAYS = 365


class AlreadyBoundError(Exception):
    """设备已绑定，携带 device_token"""
    def __init__(self, device_token: str):
        self.device_token = device_token
        super().__init__("设备已绑定")


def _generate_pairing_code() -> str:
    """生成 6 位数字配对码"""
    return f"{random.randint(0, 999999):06d}"


def request_pairing(db: Session, device_key: str) -> Tuple[str, int]:
    """
    ESP32 请求配对码。
    返回 (pairing_code, expires_in_seconds)
    """
    # 查找或创建设备记录
    device = db.query(Device).filter(Device.device_key == device_key).first()

    if device and device.is_bound and device.device_token:
        # 已绑定的设备重新请求 → 返回已有 token (可能 ESP32 NVS 被清空了)
        # 通过返回特殊标记让调用方知道
        raise AlreadyBoundError(device.device_token)

    now = datetime.utcnow()
    code = _generate_pairing_code()
    expires_at = now + PAIRING_CODE_TTL

    if device:
        # 更新已有记录的配对码
        device.pairing_code = code
        device.pairing_expires_at = expires_at
    else:
        # 新建设备记录
        device = Device(
            device_key=device_key,
            pairing_code=code,
            pairing_expires_at=expires_at,
            is_bound=False,
        )
        db.add(device)

    db.commit()
    db.refresh(device)

    logger.info(f"[Device] 配对码生成: device_key={device_key}, code={code}")
    return code, int(PAIRING_CODE_TTL.total_seconds())


def confirm_pairing(
    db: Session, user_id: int, pairing_code: str,
    device_type: Optional[str] = None, name: Optional[str] = None,
) -> Device:
    """
    App 确认配对。
    验证配对码 → 绑定用户 → 颁发 device_token → 返回 Device 对象

    V6（契约 C6 / 1.5b）：
    - device_type: clock(一人一机，锁定成员) / robot(一家一机，可切换)，缺省 clock
    - home_user_id 由绑定账号写入；时钟初始锁定 = 家庭默认成员（无成员则空=本人）
    """
    now = datetime.utcnow()

    # 查找配对码对应的设备
    device = db.query(Device).filter(
        Device.pairing_code == pairing_code,
        Device.is_bound == False,
        Device.pairing_expires_at > now,
    ).first()

    if not device:
        raise ValueError("配对码无效或已过期")

    # V6 契约 3.3 / C6：一个家庭可同时绑定多台设备（机器人 + 时钟），
    # 绑定新设备不得解绑已有设备（旧"单设备绑定"逻辑已废弃）

    # 生成 device_token (长期 JWT, type=device)
    device_token = _create_device_token(device.id, user_id)

    # 绑定
    device.user_id = user_id
    device.is_bound = True
    device.device_token = device_token
    device.pairing_code = None
    device.pairing_expires_at = None
    device.last_seen_at = now

    # V6 C6 字段：设备形态 / 归属家庭 / 锁定成员
    resolved_type = device_type if device_type in ("clock", "robot") else "clock"
    device.device_type = resolved_type
    device.home_user_id = user_id
    if name:
        device.name = name[:32]
    if resolved_type == "clock":
        # 时钟一人一机：初始锁定 = 家庭默认成员（首个创建且启用）；无成员 → 空（记本人）
        from shared.services.family_member_service import get_default_member_id

        device.locked_member_id = get_default_member_id(db, user_id)
        device.current_member_id = device.locked_member_id
    else:
        # 机器人一家一机：不锁定，当前成员初始为空（记本人）
        device.locked_member_id = None
        device.current_member_id = None

    db.commit()
    db.refresh(device)

    logger.info(
        f"[Device] 绑定成功: device_id={device.id}, user_id={user_id}, "
        f"type={device.device_type}, locked={device.locked_member_id}"
    )
    return device


def poll_pairing(db: Session, device_key: str) -> Optional[str]:
    """
    ESP32 轮询配对状态。
    返回 device_token (已绑定) 或 None (未绑定)
    """
    device = db.query(Device).filter(Device.device_key == device_key).first()

    if device and device.is_bound and device.device_token:
        # 更新最后在线时间
        device.last_seen_at = datetime.utcnow()
        db.commit()
        return device.device_token

    return None


def get_device_status(db: Session, user_id: int) -> Optional[Device]:
    """查询用户绑定的设备"""
    return db.query(Device).filter(
        Device.user_id == user_id,
        Device.is_bound == True,
    ).first()


def ensure_family_device(db: Session, user_id: int, device_id: int) -> Device:
    """读路径 device_id 校验（T25 设备详情溯源）。

    设备必须属于该家庭且已绑定；否则 ValueError（调用方转 400）。
    """
    device = db.query(Device).filter(
        Device.id == device_id,
        ((Device.home_user_id == user_id) | (Device.user_id == user_id)),
        Device.is_bound == True,  # noqa: E712
    ).first()
    if device is None:
        raise ValueError("设备不存在或不属于本家庭")
    return device


def unbind_device(db: Session, user_id: int, device_id: Optional[int] = None) -> bool:
    """解绑设备。

    device_id（V6 3.3）：指定解绑一台（校验属于该家庭）；None 时解绑第一台
    （兼容旧 App 行为：一家多机前解绑只作用于唯一设备）。
    """
    query = db.query(Device).filter(
        Device.is_bound == True,
    )
    # home_user_id 与 user_id 语义等价（1.5a 已回填），用 home_user_id 兼容未回填存量
    query = query.filter(
        (Device.home_user_id == user_id) | (Device.user_id == user_id)
    )
    if device_id is not None:
        query = query.filter(Device.id == device_id)
    else:
        query = query.order_by(Device.id.asc())
    device = query.first()

    if not device:
        return False

    device.is_bound = False
    device.user_id = None
    device.device_token = None
    device.current_member_id = None
    device.locked_member_id = None
    device.home_user_id = None
    db.commit()

    logger.info(f"[Device] 解绑: device_id={device.id}, user_id={user_id}")
    return True


def get_user_by_device_token(db: Session, device_token: str) -> Optional[User]:
    """通过 device_token 获取绑定的用户 (供 auth.py 调用)"""
    device = db.query(Device).filter(
        Device.device_token == device_token,
        Device.is_bound == True,
    ).first()

    if not device or not device.user_id:
        return None

    return db.query(User).filter(User.id == device.user_id).first()


def _create_device_token(device_id: int, user_id: int) -> str:
    """生成 device_token (长期 JWT)"""
    from shared.utils.auth import _get_signing_key, ALGORITHM
    from shared.config.settings import settings

    expire = datetime.utcnow() + timedelta(days=DEVICE_TOKEN_EXPIRE_DAYS)
    payload = {
        "sub": str(device_id),
        "user_id": user_id,
        "type": "device",
        "exp": expire,
    }
    return jwt.encode(payload, _get_signing_key(), algorithm=ALGORITHM)
