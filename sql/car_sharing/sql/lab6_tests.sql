BEGIN;
SET LOCAL search_path TO carsharing, public;
SET LOCAL client_min_messages TO notice;

CREATE FUNCTION pg_temp.expect_error(stmt text, msg text, code text DEFAULT 'P0001')
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE stmt;
    EXCEPTION WHEN OTHERS THEN
        IF SQLSTATE <> code OR strpos(SQLERRM, msg) = 0 THEN RAISE; END IF;
        RAISE NOTICE 'Ожидаемая ошибка [%] %', SQLSTATE, SQLERRM;
        RETURN;
    END;
    RAISE EXCEPTION 'Не было ожидаемой ошибки %', msg;
END;
$$;

CREATE FUNCTION pg_temp.check_result(ok boolean, label text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %', label; END IF;
    RAISE NOTICE 'PASS %', label;
END;
$$;

INSERT INTO users VALUES (-1, 'TEST-LAB-65', CURRENT_DATE, 'active', 'Тест', 'ЛР', NULL);
INSERT INTO user_document (user_id, document_number, registration_date, doc_type, expire_date, verified)
VALUES (-1, 'P-LAB-65', CURRENT_DATE - 10, 'passport', CURRENT_DATE + 10, true),
       (-1, 'D-LAB-65', CURRENT_DATE - 10, 'driver_license', CURRENT_DATE + 10, true);
INSERT INTO operating_area (area_id, name, coord_x, coord_y, radius)
VALUES (-1, 'Контроль ЛР6', 37.617600, 55.755800, 10);
INSERT INTO rate (rate_id, name, base_price, price_per_minute, price_per_km, price_late_fee,
                  effective_from, waiting_price_per_minute, free_wait_minutes)
VALUES (-1, 'Контроль ЛР6', 100, 12, 8, 0, CURRENT_DATE - 1, 5, 10);
INSERT INTO car (car_id, plate_number, area_id, brand, model, status, year, color, vin)
VALUES (-1, 'TEST-LAB-65', -1, 'Test', 'Lab', 'available', 2025, 'black', 'LAB65000000000001');

DO $tests$
DECLARE
    t timestamptz := clock_timestamp();
    s text;
    d text;
    x bigint;
    k integer;
    cid bigint;
    new_damage boolean;
BEGIN
    s := 'INSERT INTO booking (booking_id,user_id,car_id,rate_id,book_status,created_at,reserved_until) ';
    INSERT INTO booking (booking_id,user_id,car_id,rate_id,book_status,created_at,reserved_until)
    VALUES (-1,-1,-1,-1,'confirmed',t,t+'1 h'::interval);
    PERFORM pg_temp.check_result(EXISTS(SELECT FROM booking WHERE booking_id=-1), 'B01');
    PERFORM pg_temp.expect_error(s ||
        $q$VALUES(-2,-1,-1,-1,'confirmed',now(),now()+interval '30 min')$q$, 'бронированием №-1');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM booking WHERE booking_id=-2), 'B02');
    INSERT INTO booking (booking_id,user_id,car_id,rate_id,book_status,created_at,reserved_until)
    VALUES (-2,-1,-1,-1,'confirmed',t+'1 h'::interval,t+'2 h'::interval);
    PERFORM pg_temp.check_result(EXISTS(SELECT FROM booking WHERE booking_id=-2), 'B03');
    PERFORM pg_temp.expect_error(
        $q$UPDATE booking SET created_at=now() WHERE booking_id=-2$q$, 'бронированием №-1');
    PERFORM pg_temp.check_result((SELECT created_at=t+'1 h'::interval FROM booking WHERE booking_id=-2), 'B04');
    PERFORM pg_temp.expect_error(s ||
        $q$VALUES(-3,-1,-1,-1,'confirmed',now(),now())$q$, 'Некорректный период');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM booking WHERE booking_id=-3), 'B05');
    UPDATE booking SET book_status='completed' WHERE booking_id=-1;
    INSERT INTO rent (rent_id,booking_id,"start",rent_status) VALUES(-1,-1,t,'active');
    s := s || $q$VALUES(-3,-1,-1,-1,'confirmed',now(),now()+interval '30 min')$q$;
    PERFORM pg_temp.expect_error(s,'арендой №-1');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM booking WHERE booking_id=-3), 'B06');
    UPDATE rent SET "end"=t+'1 min'::interval,rent_status='completed' WHERE rent_id=-1;
    INSERT INTO service_order(order_id,car_id,service_id,created_at,status) VALUES(-1,-1,1,t,'open');
    PERFORM pg_temp.expect_error(s,'Заказ №-1');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM booking WHERE booking_id=-3), 'B07');
    UPDATE service_order SET status='closed' WHERE order_id=-1;
    UPDATE car SET status='service' WHERE car_id=-1;
    PERFORM pg_temp.expect_error(s,'недоступен. Статус: service');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM booking WHERE booking_id=-3), 'B08');
    UPDATE booking SET book_status='cancelled' WHERE booking_id=-2;
    PERFORM pg_temp.check_result((SELECT book_status='cancelled' FROM booking WHERE booking_id=-2), 'B09');
    UPDATE car SET status='available' WHERE car_id=-1;
    PERFORM pg_temp.expect_error(s ||
        $q$,(-4,-1,-1,-1,'confirmed',now(),now()+interval '10 min')$q$, 'бронированием №-3');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM booking WHERE booking_id IN(-3,-4)), 'B10');

    INSERT INTO car_inspection(inspection_id,car_id,rent_id,created_at,result,inspection_type)
    VALUES(-1,-1,-1,t,'damage','final'),(-2,-1,-1,t,'damage','final');
    INSERT INTO defect(defect_id,inspection_id,degree_of_damage,detected_at,defect_key)
    VALUES(-1,-1,'minor',t,'  Door  ');
    PERFORM pg_temp.check_result((SELECT car_id=-1 AND defect_key='door' FROM defect WHERE defect_id=-1),'D01');
    d := 'INSERT INTO defect(defect_id,inspection_id,degree_of_damage,detected_at,defect_key) ';
    PERFORM pg_temp.expect_error(d ||
        $q$VALUES(-2,-999,'minor',clock_timestamp(),'other')$q$, 'Осмотр №-999 не существует');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM defect WHERE defect_id=-2), 'D02');
    PERFORM pg_temp.expect_error(d ||
        $q$VALUES(-2,-1,'minor',now()-interval '1 h','other')$q$, 'раньше даты осмотра');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM defect WHERE defect_id=-2), 'D03');
    PERFORM pg_temp.expect_error(d ||
        $q$VALUES(-2,-2,'minor',clock_timestamp(),'door')$q$, 'уже зарегистрирован');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM defect WHERE defect_id=-2), 'D04');
    INSERT INTO defect(defect_id,inspection_id,degree_of_damage,detected_at,defect_key,previous_defect_id)
    VALUES(-2,-2,'minor',t,'door',-1);
    PERFORM pg_temp.check_result((SELECT previous_defect_id=-1 FROM defect WHERE defect_id=-2),'D05');
    UPDATE defect SET degree_of_damage='severe' WHERE defect_id=-2;
    PERFORM pg_temp.check_result((SELECT degree_of_damage='severe' FROM defect WHERE defect_id=-2),'D06');
    DELETE FROM defect WHERE defect_id=-2;
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM defect WHERE defect_id=-2),'D07');
    UPDATE car_inspection SET inspection_status='completed' WHERE inspection_id=-1;
    PERFORM pg_temp.expect_error(d ||
        $q$VALUES(-2,-1,'minor',clock_timestamp(),'other')$q$, 'не открыт');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM defect WHERE defect_id=-2),'D08');
    PERFORM pg_temp.expect_error($q$UPDATE defect SET degree_of_damage='severe' WHERE defect_id=-1$q$,
                                 'нельзя изменить');
    PERFORM pg_temp.check_result((SELECT degree_of_damage='minor' FROM defect WHERE defect_id=-1),'D09');
    PERFORM pg_temp.expect_error('DELETE FROM defect WHERE defect_id=-1','нельзя изменить');
    PERFORM pg_temp.check_result(EXISTS(SELECT FROM defect WHERE defect_id=-1),'D10');
    PERFORM pg_temp.expect_error(d ||
        $q$VALUES(-3,-2,'minor',clock_timestamp(),'mirror'),(-4,-2,'minor',clock_timestamp(),'mirror')$q$,
        'уже зарегистрирован');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM defect WHERE defect_id IN(-3,-4)), 'D11');

    BEGIN
    INSERT INTO booking(booking_id,user_id,car_id,rate_id,book_status,created_at,reserved_until)
    VALUES(-5,-1,-1,-1,'confirmed',t-'19 min 30 s'::interval,t+'20 min'::interval);
    INSERT INTO car_inspection(inspection_id,car_id,booking_id,created_at,result,inspection_type,odometer_km)
    VALUES(-5,-1,-5,t,'ok','initial',1000);
    s := 'CALL carsharing.start_rent(-1,-5,-5)';
    PERFORM pg_temp.expect_error('CALL carsharing.start_rent(1,-5,-5)','другому пользователю');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM rent WHERE booking_id=-5),'S01');
    UPDATE users SET status='blocked' WHERE user_id=-1;
    PERFORM pg_temp.expect_error(s,'заблокирован');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM rent WHERE booking_id=-5),'S02');
    UPDATE users SET status='active' WHERE user_id=-1;
    UPDATE user_document SET verified=false WHERE user_id=-1 AND doc_type='passport';
    PERFORM pg_temp.expect_error(s,'документов');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM rent WHERE booking_id=-5),'S03');
    UPDATE user_document SET verified=true WHERE user_id=-1;
    PERFORM pg_temp.expect_error(s,'Начальный осмотр');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM rent WHERE booking_id=-5),'S04');
    UPDATE car_inspection SET inspection_status='completed' WHERE inspection_id=-5;
    UPDATE service_order SET status='in_progress' WHERE order_id=-1;
    PERFORM pg_temp.expect_error(s,'в обслуживании');
    PERFORM pg_temp.check_result(NOT EXISTS(SELECT FROM rent WHERE booking_id=-5),'S05');
    UPDATE service_order SET status='closed' WHERE order_id=-1;
    CALL carsharing.start_rent(-1,-5,-5);
    SELECT rent_id INTO x FROM rent WHERE booking_id=-5;
    PERFORM pg_temp.check_result((SELECT r.rent_status='active' AND b.book_status='completed'
        AND c.status='rented' AND i.rent_id=x AND r.waiting_minutes=10 AND r.base_price_snapshot=100
        FROM rent r JOIN booking b USING(booking_id) JOIN car c USING(car_id)
        JOIN car_inspection i ON i.inspection_id=-5 WHERE r.rent_id=x),'S06');
    PERFORM pg_temp.expect_error(s,'не подтверждено');
    PERFORM pg_temp.check_result((SELECT count(*)=1 FROM rent WHERE booking_id=-5),'S07');

    RAISE SQLSTATE 'Z0065' USING MESSAGE = 'Откат сценария старта';
    EXCEPTION WHEN SQLSTATE 'Z0065' THEN NULL;
    END;
    FOR k IN 1..7 LOOP
      BEGIN
        cid := -100-k;
        new_damage := k IN (2,7);
        UPDATE car SET status='rented' WHERE car_id=-1;
        INSERT INTO booking(booking_id,user_id,car_id,rate_id,book_status,created_at)
        VALUES(cid,-1,-1,-1,'completed',t-'80 min'::interval);
        INSERT INTO rent(rent_id,booking_id,"start",rent_status,start_odometer_km,
                         base_price_snapshot,minute_price_snapshot,km_price_snapshot,waiting_price_snapshot,
                         waiting_minutes,zone_x,zone_y,zone_radius)
        VALUES(cid,cid,clock_timestamp()-interval '59 min 30 s','active',1000,
               100,12,8,5,10,37.617600,55.755800,10);
        INSERT INTO car_inspection(inspection_id,car_id,rent_id,booking_id,created_at,result,
                                   inspection_type,odometer_km)
        VALUES(cid,-1,cid,cid,clock_timestamp(),CASE WHEN new_damage THEN 'damage' ELSE 'ok' END,'final',1015);
        IF new_damage THEN
            INSERT INTO defect(inspection_id,degree_of_damage,detected_at,defect_key)
            VALUES(cid,'minor',clock_timestamp(),'bumper-'||k);
        END IF;
        IF k<>5 THEN UPDATE car_inspection SET inspection_status='completed' WHERE inspection_id=cid; END IF;
        s := format('CALL carsharing.finish_rent(%s,1015,37.6176,55.7558,%s)',cid,cid);
        IF k IN (1,2,6) THEN
            EXECUTE s;
            IF k=6 THEN PERFORM pg_temp.expect_error(s,'уже завершена'); END IF;
            PERFORM pg_temp.check_result(
                (SELECT rent_status='completed' AND rent_charge=940 AND waiting_charge=50 FROM rent WHERE rent_id=cid)
                AND (SELECT count(*)=1 AND min(amount)=990 AND min(status)='pending' FROM payment WHERE rent_id=cid)
                AND (SELECT status=(CASE WHEN new_damage THEN 'service' ELSE 'available' END) FROM car WHERE car_id=-1)
                AND (SELECT count(*)=(CASE WHEN new_damage THEN 1 ELSE 0 END) FROM rental_dispute WHERE rent_id=cid),
                'F0'||k);
        ELSE
            CASE k
            WHEN 3 THEN PERFORM pg_temp.expect_error(replace(s,'37.6176,55.7558','0,0'),'вне разрешённой зоны');
            WHEN 4 THEN PERFORM pg_temp.expect_error(replace(s,'1015','999'),'показания одометра');
            WHEN 5 THEN PERFORM pg_temp.expect_error(s,'Контрольный осмотр');
            WHEN 7 THEN
                INSERT INTO payment(rent_id,status,created_at,payment_type,amount)
                VALUES(cid,'pending',clock_timestamp(),'rent',1);
                PERFORM pg_temp.expect_error(s,'payment_rent_id_key','23505');
            END CASE;
            PERFORM pg_temp.check_result(
                (SELECT rent_status='active' AND "end" IS NULL AND rent_charge IS NULL FROM rent WHERE rent_id=cid)
                AND (SELECT status='rented' FROM car WHERE car_id=-1)
                AND NOT EXISTS(SELECT FROM rental_dispute WHERE rent_id=cid)
                AND (SELECT count(*)=(CASE WHEN k=7 THEN 1 ELSE 0 END) AND COALESCE(sum(amount),0)=
                    (CASE WHEN k=7 THEN 1 ELSE 0 END) FROM payment WHERE rent_id=cid), 'F0'||k);
        END IF;
        RAISE SQLSTATE 'Z0065' USING MESSAGE = 'Откат отдельного сценария завершения';
      EXCEPTION WHEN SQLSTATE 'Z0065' THEN NULL;
      END;
    END LOOP;
END;
$tests$;
ROLLBACK;
