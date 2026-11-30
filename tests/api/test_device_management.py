# -*- coding: utf-8 -*-
"""3.3 后端承接：设备列表 / 改名 / App 远程切换当前成员 / 按 id 解绑

契约 C1：设备 current_member_id 变化必须 bump 成员版本号（否则 App 远程切人
后设备比对 version 不变会漏掉）。
契约 C4：时钟锁定成员不可远程切换（clock 拒绝），机器人可切。
"""
import pytest

from shared.services.family_member_service import get_member_version


@pytest.fixture
def two_devices(db_session, family_user, family):
    """一台机器人 + 一台时钟（锁奶奶）"""
    from tests.conftest import _make_device
    robot = _make_device(db_session, family_user, device_type="robot")
    clock = _make_device(
        db_session, family_user, device_type="clock",
        locked_member=family["members"][0], key_suffix="02",
    )
    return {"robot": robot, "clock": clock}


def _headers(token):
    return {"Authorization": f"Bearer {token}"}


# ============================================================
# 设备列表
# ============================================================

def test_device_list_returns_all_bound(client, user_token, two_devices):
    """GET /api/device/list → 返回家庭全部绑定设备（含六列）"""
    resp = client.get("/api/device/list", headers=_headers(user_token))
    assert resp.status_code == 200
    body = resp.json()
    assert body["success"] is True
    devices = body["data"]["devices"]
    assert len(devices) == 2
    types = {d["device_type"] for d in devices}
    assert types == {"robot", "clock"}
    robot = next(d for d in devices if d["device_type"] == "robot")
    assert "name" in robot and "current_member_id" in robot
    assert "locked_member_id" in robot and "firmware_version" in robot
    assert "last_seen_at" in robot


def test_device_list_empty(client, family_user, user_token):
    """无绑定设备 → 空列表而非报错"""
    resp = client.get("/api/device/list", headers=_headers(user_token))
    assert resp.status_code == 200
    assert resp.json()["data"]["devices"] == []


# ============================================================
# App 远程切换当前成员（机器人）
# ============================================================

def test_set_current_member_updates_device_and_version(
    client, user_token, db_session, family_user, family, two_devices
):
    """切到爸爸 → 设备 current_member_id 更新且成员版本号 +1（契约 C1）"""
    robot = two_devices["robot"]
    dad = family["members"][1]
    before_version = get_member_version(db_session, family_user.id)

    resp = client.post(
        "/api/device/set-current-member",
        headers=_headers(user_token),
        json={"device_id": robot.id, "member_id": dad.id},
    )
    assert resp.status_code == 200
    assert resp.json()["success"] is True

    db_session.expire_all()
    db_session.refresh(robot)
    assert robot.current_member_id == dad.id
    after_version = get_member_version(db_session, family_user.id)
    assert after_version == before_version + 1


def test_set_current_member_rejects_clock(client, user_token, two_devices):
    """时钟锁定成员不可切（C4 设备形态差异）"""
    resp = client.post(
        "/api/device/set-current-member",
        headers=_headers(user_token),
        json={"device_id": two_devices["clock"].id, "member_id": 1},
    )
    assert resp.status_code == 400


def test_set_current_member_rejects_foreign_member(
    client, user_token, family_user, family, two_devices
):
    """串号成员 → 400 安全拒绝"""
    resp = client.post(
        "/api/device/set-current-member",
        headers=_headers(user_token),
        json={"device_id": two_devices["robot"].id, "member_id": 999999},
    )
    assert resp.status_code == 400


def test_set_current_member_rejects_inactive_member(
    client, user_token, db_session, family_user, family, two_devices
):
    """停用成员 → 400"""
    dad = family["members"][1]
    dad.is_active = False
    db_session.commit()
    resp = client.post(
        "/api/device/set-current-member",
        headers=_headers(user_token),
        json={"device_id": two_devices["robot"].id, "member_id": dad.id},
    )
    assert resp.status_code == 400


def test_set_current_member_not_in_family_device(
    client, user_token, db_session, family_user, two_devices, family
):
    """device_id 不属于本家庭 → 404"""
    other = _mk_other_device(db_session, family_user)
    resp = client.post(
        "/api/device/set-current-member",
        headers=_headers(user_token),
        json={"device_id": other.id, "member_id": 1},
    )
    assert resp.status_code in (400, 404)


def _mk_other_device(db_session, family_user):
    from shared.models.device_models import Device
    d = Device(
        user_id=family_user.id,
        device_key="TEST:OTHER:DEV",
        is_bound=False,
        device_type="robot",
    )
    db_session.add(d)
    db_session.commit()
    return d


# ============================================================
# 改名
# ============================================================

def test_rename_device(client, user_token, db_session, two_devices):
    robot = two_devices["robot"]
    resp = client.post(
        "/api/device/rename",
        headers=_headers(user_token),
        json={"device_id": robot.id, "name": "客厅小谷"},
    )
    assert resp.status_code == 200
    db_session.expire_all()
    db_session.refresh(robot)
    assert robot.name == "客厅小谷"


def test_rename_device_rejects_too_long(client, user_token, two_devices):
    """名字超 32 字 → 被校验拒绝（400/422 均为拒绝语义）"""
    resp = client.post(
        "/api/device/rename",
        headers=_headers(user_token),
        json={"device_id": two_devices["robot"].id, "name": "x" * 33},
    )
    assert resp.status_code in (400, 422)


# ============================================================
# 按 id 解绑（兼容旧行为：不传 device_id 解第一台）
# ============================================================

def test_unbind_by_device_id(client, user_token, db_session, two_devices):
    clock = two_devices["clock"]
    resp = client.post(
        "/api/device/unbind",
        headers=_headers(user_token),
        json={"device_id": clock.id},
    )
    assert resp.status_code == 200
    db_session.expire_all()
    db_session.refresh(clock)
    assert clock.is_bound is False
    # 机器人不受影响
    db_session.refresh(two_devices["robot"])
    assert two_devices["robot"].is_bound is True
