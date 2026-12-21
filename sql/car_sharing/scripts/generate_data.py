#!/usr/bin/env python3
from __future__ import annotations

import argparse
from collections import defaultdict
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
from functools import lru_cache
import os
import random
import sys

from faker import Faker
import psycopg
from psycopg import sql

DEFAULT_DSN = "dbname=car_sharing"
TABLES = (
    "users", "user_document", "operating_area", "car", "rate", "booking",
    "rent", "car_inspection", "defect", "defect_photo", "refund", "fine",
    "payment", "service", "service_order", "spare_part", "service_job",
)


@lru_cache(maxsize=64)
def insert_query(table: str, columns: tuple[str, ...], primary_key: str) -> sql.Composed:
    return sql.SQL("INSERT INTO {} ({}) VALUES ({}) RETURNING {}").format(
        sql.Identifier("carsharing", table),
        sql.SQL(", ").join(map(sql.Identifier, columns)),
        sql.SQL(", ").join(sql.Placeholder() for _ in columns),
        sql.Identifier(primary_key),
    )


def insert(cur: psycopg.Cursor, table: str, primary_key: str, **fields: object) -> int:
    cur.execute(insert_query(table, tuple(fields), primary_key), tuple(fields.values()))
    row = cur.fetchone()
    assert row is not None
    return int(row[0])


def read_ids(cur: psycopg.Cursor, table: str, column: str) -> list[int]:
    query = sql.SQL("SELECT {} FROM {} ORDER BY {}").format(
        sql.Identifier(column), sql.Identifier("carsharing", table), sql.Identifier(column)
    )
    cur.execute(query)
    return [int(row[0]) for row in cur.fetchall()]


def make_plate(index: int) -> str:
    alphabet = "ABEKMHOPCTYX"
    number = index % 999 + 1
    block = index // 999
    a = alphabet[block % len(alphabet)]
    b = alphabet[(block // len(alphabet)) % len(alphabet)]
    c = alphabet[(block // len(alphabet) ** 2) % len(alphabet)]
    return f"{a}{number:03d}{b}{c}777"


def make_vin(rng: random.Random) -> str:
    alphabet = "ABCDEFGHJKLMNPRSTUVWXYZ0123456789"
    return "".join(rng.choices(alphabet, k=17))


def generate(cur: psycopg.Cursor, args: argparse.Namespace) -> None:
    rng = random.Random(args.seed)
    fake = Faker("ru_RU")
    fake.seed_instance(args.seed)
    base_day = date.fromisoformat(args.base_date)
    base = datetime.combine(base_day, datetime.min.time(), tzinfo=timezone.utc)

    areas = read_ids(cur, "operating_area", "area_id")
    rates = read_ids(cur, "rate", "rate_id")
    services = read_ids(cur, "service", "service_id")
    parts = read_ids(cur, "spare_part", "part_id")
    if not (areas and rates and services and parts):
        raise ValueError("Нет справочников. Сначала выполните sql/01_schema.sql и sql/02_seed.sql.")

    cur.execute("SELECT EXISTS(SELECT 1 FROM carsharing.users) OR "
                "EXISTS(SELECT 1 FROM carsharing.car) OR "
                "EXISTS(SELECT 1 FROM carsharing.booking)")
    if cur.fetchone()[0]:
        raise ValueError("Тестовые записи уже есть: сначала пересоздайте БД (scripts/recreate.sh).")

    user_ids: list[int] = []
    active_user_ids: list[int] = []
    registration_offset = max(365, (args.bookings // args.cars + 4) * 5 + 60)
    for i in range(args.users):
        registered = base_day - timedelta(days=registration_offset + rng.randrange(366))
        status = "blocked" if i > 0 and rng.random() < 0.03 else "active"
        user_id = insert(
            cur, "users", "user_id",
            phone_number=f"+7999{i + 1:07d}",
            registration_date=registered,
            status=status,
            first_name=fake.first_name(),
            last_name=fake.last_name(),
            email=f"user{i + 1}@example.test",
        )
        user_ids.append(user_id)
        if status == "active":
            active_user_ids.append(user_id)
        if rng.random() < 0.9:
            document_date = registered + timedelta(days=rng.randint(0, 30))
            insert(
                cur, "user_document", "document_id",
                user_id=user_id,
                document_number=f"P{i + 1:010d}",
                registration_date=document_date,
                doc_type="passport",
                expire_date=document_date + timedelta(days=3650),
            )
        if rng.random() < 0.65:
            document_date = registered + timedelta(days=rng.randint(0, 30))
            insert(
                cur, "user_document", "document_id",
                user_id=user_id,
                document_number=f"DL{i + 1:010d}",
                registration_date=document_date,
                doc_type="driver_license",
                expire_date=document_date + timedelta(days=3650),
            )

    if not active_user_ids:
        raise ValueError("Не удалось создать активных пользователей")

    catalogue = [
        ("Kia", "Rio"), ("Hyundai", "Solaris"),
        ("Volkswagen", "Polo"), ("Skoda", "Rapid"),
        ("Renault", "Logan"), ("Haval", "Jolion"),
    ]
    colors = ("white", "black", "silver", "blue", "red", "grey")
    car_ids: list[int] = []
    for i in range(args.cars):
        brand, model = rng.choice(catalogue)
        car_id = insert(
            cur, "car", "car_id",
            plate_number=make_plate(i),
            area_id=rng.choice(areas) if rng.random() < 0.9 else None,
            brand=brand, model=model,
            status="available",
            year=rng.randint(2017, 2025), color=rng.choice(colors),
            vin=make_vin(rng),
        )
        car_ids.append(car_id)

    booked_cars: set[int] = set()
    rent_counts: defaultdict[int, int] = defaultdict(int)
    defects_by_car: defaultdict[int, list[tuple[int, datetime]]] = defaultdict(list)
    for i in range(args.bookings):
        car_id = car_ids[i % len(car_ids)]
        user_id = rng.choice(active_user_ids)
        rate_id = rng.choice(rates)
        roll = rng.random()
        book_status = "completed" if roll < 0.76 else ("cancelled" if roll < 0.9 else "confirmed")
        if book_status == "confirmed":
            candidates = [cid for cid in car_ids if cid not in booked_cars]
            if candidates:
                car_id = rng.choice(candidates)
                booked_cars.add(car_id)
                cur.execute("UPDATE carsharing.car SET status = 'booked' WHERE car_id = %s", (car_id,))
            else:
                book_status = "cancelled"

        if book_status == "completed":
            rent_counts[car_id] += 1
            start_at = base - timedelta(days=rent_counts[car_id] * 4 + 7,
                                        hours=rng.randint(0, 16))
            created_at = start_at - timedelta(hours=rng.randint(1, 36))
        elif book_status == "confirmed":
            created_at = base - timedelta(hours=rng.randint(0, 20))
        else:
            created_at = base - timedelta(days=rng.randint(1, 90))

        booking_id = insert(
            cur, "booking", "booking_id",
            user_id=user_id, car_id=car_id, rate_id=rate_id,
            book_status=book_status, created_at=created_at,
        )
        if book_status != "completed":
            continue

        end_at = start_at + timedelta(minutes=rng.randint(15, 180))
        rent_id = insert(
            cur, "rent", "rent_id",
            booking_id=booking_id, start=start_at, end=end_at, rent_status="completed",
        )
        rent_payment_status = rng.choices(
            ("paid", "pending", "failed"), weights=(94, 4, 2), k=1
        )[0]
        insert(
            cur, "payment", "payment_id",
            fine_id=None, refund_id=None, rent_id=rent_id,
            status=rent_payment_status, created_at=end_at + timedelta(minutes=5),
            payment_type="rent",
        )
        if rent_payment_status == "paid" and rng.random() < 0.09:
            refund_id = insert(
                cur, "refund", "refund_id", user_id=user_id,
                currency="RUB", price=Decimal(rng.randint(50, 1500)),
                reason=rng.choice(("Перерасчёт тарифа", "Возврат переплаты", "Акция и компенсация")),
            )
            insert(
                cur, "payment", "payment_id",
                fine_id=None, refund_id=refund_id, rent_id=None,
                status="paid", created_at=end_at + timedelta(days=1),
                payment_type="refund",
            )

        inspection_at = end_at + timedelta(minutes=rng.randint(5, 120))
        damage = rng.random() < 0.25
        inspection_id = insert(
            cur, "car_inspection", "inspection_id",
            car_id=car_id, rent_id=rent_id,
            comment="Обнаружены повреждения" if damage else "Автомобиль исправен",
            created_at=inspection_at, result="damage" if damage else "ok",
        )
        if damage:
            for _ in range(rng.randint(1, 2)):
                degree = rng.choices(
                    ("minor", "moderate", "severe"), weights=(60, 30, 10), k=1
                )[0]
                defect_id = insert(
                    cur, "defect", "defect_id",
                    inspection_id=inspection_id, degree_of_damage=degree,
                )
                defects_by_car[car_id].append((defect_id, inspection_at))
                for number in range(1, rng.randint(1, 3) + 1):
                    insert(
                        cur, "defect_photo", "photo_id",
                        defect_id=defect_id,
                        attached_file=f"fixtures/defects/defect_{defect_id}_{number}.jpg",
                    )
                if rng.random() < 0.65:
                    fine_id = insert(
                        cur, "fine", "fine_id",
                        rent_id=rent_id, defect_id=defect_id,
                        cause=f"Повреждение автомобиля: {degree}",
                        cost=Decimal(rng.randint(500, 20000)),
                        date=inspection_at.date(),
                    )
                    insert(
                        cur, "payment", "payment_id",
                        fine_id=fine_id, refund_id=None, rent_id=None,
                        status=rng.choice(("paid", "pending")),
                        created_at=inspection_at + timedelta(hours=1),
                        payment_type="fine",
                    )
        elif rng.random() < 0.07:
            fine_id = insert(
                cur, "fine", "fine_id",
                rent_id=rent_id, defect_id=None,
                cause="Нарушение правил завершения аренды",
                cost=Decimal(rng.randint(200, 2500)), date=inspection_at.date(),
            )
            insert(
                cur, "payment", "payment_id",
                fine_id=fine_id, refund_id=None, rent_id=None,
                status="pending", created_at=inspection_at + timedelta(hours=1),
                payment_type="fine",
            )

    for car_id, related_defects in defects_by_car.items():
        selected = [(did, at) for did, at in related_defects if rng.random() < 0.55]
        for start in range(0, len(selected), 3):
            block = selected[start:start + 3]
            service_created = max(at for _, at in block) + timedelta(days=1)
            order_id = insert(
                cur, "service_order", "order_id",
                car_id=car_id, service_id=rng.choice(services),
                created_at=service_created,
                executor=fake.name(), status="closed",
            )
            for defect_id, _ in block:
                part_id = rng.choice(parts) if rng.random() < 0.85 else None
                insert(
                    cur, "service_job", "job_id",
                    order_id=order_id, defect_id=defect_id, part_id=part_id,
                    cost=Decimal(rng.randint(700, 25000)),
                    job_type=rng.choice(("Замена детали", "Рихтовка", "Покраска", "Диагностика")),
                )


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Генерация связанных тестовых данных для FA")
    parser.add_argument("--dsn", default=os.environ.get("DATABASE_URL", DEFAULT_DSN),
                        help="PostgreSQL DSN (или переменная DATABASE_URL)")
    parser.add_argument("--users", type=int, default=100, help="Число пользователей")
    parser.add_argument("--cars", type=int, default=30, help="Число машин")
    parser.add_argument("--bookings", type=int, default=250, help="Число бронирований")
    parser.add_argument("--seed", type=int, default=42, help="Seed псевдослучайного генератора")
    parser.add_argument("--base-date", default="2026-10-01",
                        help="Опорная дата YYYY-MM-DD для тестовых событий")
    args = parser.parse_args()
    if args.users < 1 or args.users > 9999999:
        parser.error("--users должно быть от 1 до 9999999")
    if args.cars < 1 or args.cars > 100000:
        parser.error("--cars должно быть от 1 до 100000")
    if args.bookings < 0:
        parser.error("--bookings должно быть неотрицательным")
    try:
        date.fromisoformat(args.base_date)
    except ValueError:
        parser.error("--base-date: требуется дата формата YYYY-MM-DD")
    return args


def main() -> int:
    args = parse_args()
    try:
        with psycopg.connect(args.dsn) as conn:
            with conn.cursor() as cur:
                generate(cur, args)
                print("\nКоличество строк по таблицам (включая начальные справочники):")
                for table in TABLES:
                    cur.execute(
                        sql.SQL("SELECT count(*) FROM {}").format(sql.Identifier("carsharing", table))
                    )
                    print(f"  {table:18s} {cur.fetchone()[0]:>7}")
        print("\nГотово: транзакция успешно зафиксирована.")
        return 0
    except (psycopg.Error, ValueError) as exc:
        print(f"Ошибка генерации: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
