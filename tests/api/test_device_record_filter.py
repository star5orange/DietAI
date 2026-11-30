# -*- coding: utf-8 -*-
"""3.3 补齐：GET 记录接口按 device_id 过滤（T25 设备详情"最近记录溯源"）

语义：device_id 不传=不过滤（现状）；传=只返回该设备上报的记录；
串号设备（不属于本家庭）→ 400。
"""
import pytest
from datetime import date, datetime

from shared.models.food_models import FoodRecord
from shared.models.water_models import WaterIntakeRecord


@pytest.fixture
def device_records(db_session, family_user, family, robot_device, clock_device):
    """本人/奶奶 各一条带 device_id 的记录 + 一条无 device_id 的"""
    robot = robot_device
    clock = clock_device
    today = date.today()
    grandma = family["members"][0]

    def _water(ml, device_key=None, member_id=None):
        w = WaterIntakeRecord(
            user_id=family_user.id,
            amount_ml=ml,
            record_time=datetime.combine(today, datetime.min.time().replace(hour=9)),
            device_id=device_key,
            member_id=member_id,
        )
        db_session.add(w)
        db_session.flush()
        return w

    def _food(name, device_key=None):
        r = FoodRecord(
            user_id=family_user.id,
            record_date=today,
            record_time=datetime.combine(today, datetime.min.time().replace(hour=12)),
            meal_type=1,
            food_name=name,
            recording_method=1,
            analysis_status=3,
            device_id=device_key,
        )
        db_session.add(r)
        db_session.flush()
        return r

    data = {
        "robot": robot,
        "clock": clock,
        "robot_water": _water(300, robot.device_key, grandma.id),
        "clock_water": _water(200, clock.device_key, grandma.id),
        "manual_water": _water(100, None, None),
        "robot_food": _food("机器人拍的", robot.device_key),
    }
    db_session.commit()
    return data


def _headers(token):
    return {"Authorization": f"Bearer {token}"}


def test_water_records_filter_by_device(client, user_token, device_records):
    """device_id=机器人 → 只返回该设备上报的记录"""
    robot = device_records["robot"]
    resp = client.get(
        "/api/water/records", headers=_headers(user_token),
        params={"device_id": robot.id},
    )
    assert resp.status_code == 200
    records = resp.json()["data"]
    assert len(records) == 1
    assert records[0]["amount_ml"] == 300


def test_water_records_filter_by_device_clock(client, user_token, device_records):
    """device_id=时钟 → 只返回时钟的记录"""
    clock = device_records["clock"]
    resp = client.get(
        "/api/water/records", headers=_headers(user_token),
        params={"device_id": clock.id},
    )
    assert resp.status_code == 200
    records = resp.json()["data"]
    assert len(records) == 1
    assert records[0]["amount_ml"] == 200


def test_water_records_reject_foreign_device(client, user_token, device_records):
    """串号设备 → 400"""
    resp = client.get(
        "/api/water/records", headers=_headers(user_token),
        params={"device_id": 999999},
    )
    assert resp.status_code == 400


def test_food_records_filter_by_device(client, user_token, device_records):
    """food 记录按 device_id 过滤"""
    robot = device_records["robot"]
    resp = client.get(
        "/api/foods/records", headers=_headers(user_token),
        params={"device_id": robot.id},
    )
    assert resp.status_code == 200
    data = resp.json()["data"]
    records = data["records"] if isinstance(data, dict) else data
    assert len(records) == 1
    assert records[0]["food_name"] == "机器人拍的"


def test_food_records_reject_foreign_device(client, user_token, device_records):
    """food 记录串号设备 → 400"""
    resp = client.get(
        "/api/foods/records", headers=_headers(user_token),
        params={"device_id": 999999},
    )
    assert resp.status_code == 400
