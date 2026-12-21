BEGIN;
SET LOCAL search_path TO carsharing, public;

INSERT INTO operating_area (area_id, name, boundaries_description, coord_x, coord_y, radius) VALUES
 (1, 'Центральная', 'Условная зона вокруг центра Москвы (демоданные)', 37.617600, 55.755800, 4000),
 (2, 'Северная',   'Условная северная зона Москвы (демоданные)',        37.577000, 55.825000, 5500),
 (3, 'Южная',     'Условная южная зона Москвы (демоданные)',          37.640000, 55.680000, 6500),
 (4, 'Западная',  'Условная западная зона Москвы (демоданные)',       37.490000, 55.740000, 6000);

INSERT INTO rate (rate_id, name, base_price, price_per_minute, price_per_km,
                  price_late_fee, effective_from, effective_to) VALUES
 (1, 'Базовый', 49.00, 11.50, 0.00, 18.00, '2026-01-01', NULL),
 (2, 'Комфорт', 89.00, 17.90, 0.00, 28.00, '2026-01-01', NULL),
 (3, 'Поминутный + километры', 39.00, 7.00, 5.50, 15.00, '2026-01-01', NULL);

INSERT INTO service (service_id, adress, contact_name, contact_phone, status) VALUES
 (1, 'Москва, Учебная улица, д. 1', 'Алексей Петров', '+79990001001', 'active'),
 (2, 'Москва, Учебный проезд, д. 2', 'Мария Орлова', '+79990001002', 'active'),
 (3, 'Москва, Тестовая улица, д. 3', 'Иван Соколов', '+79990001003', 'active');

INSERT INTO spare_part (part_id, name, quantity) VALUES
 (1, 'Боковое зеркало', 80),
 (2, 'Передний бампер', 50),
 (3, 'Задний бампер', 50),
 (4, 'Фара', 70),
 (5, 'Дверная ручка', 90),
 (6, 'Лобовое стекло', 30),
 (7, 'Комплект крепежа', 200);

SELECT setval(pg_get_serial_sequence('carsharing.operating_area', 'area_id'),
              (SELECT MAX(area_id) FROM operating_area), true);
SELECT setval(pg_get_serial_sequence('carsharing.rate', 'rate_id'),
              (SELECT MAX(rate_id) FROM rate), true);
SELECT setval(pg_get_serial_sequence('carsharing.service', 'service_id'),
              (SELECT MAX(service_id) FROM service), true);
SELECT setval(pg_get_serial_sequence('carsharing.spare_part', 'part_id'),
              (SELECT MAX(part_id) FROM spare_part), true);

COMMIT;
