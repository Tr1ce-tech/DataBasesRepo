SET TIME ZONE 'UTC';

WITH completed_rents AS (
    SELECT b.car_id, r."start" AS t1, r."end" AS t2,
           EXTRACT(EPOCH FROM (r."end" - r."start")) / 60 AS minutes,
           t.base_price, t.price_per_minute
    FROM carsharing.rent r
    JOIN carsharing.booking b USING (booking_id)
    JOIN carsharing.rate t USING (rate_id)
    WHERE r.rent_status = 'completed' AND r."end" IS NOT NULL
), months AS (
    SELECT generate_series(date_trunc('month', MIN(t1)),
                           date_trunc('month', MAX(t2)),
                           INTERVAL '1 month') AS m
    FROM completed_rents
), rent_metrics AS (
    SELECT car_id, date_trunc('month', t2) AS m, COUNT(*) AS n,
           AVG(minutes) AS mean_minutes,
           SUM(base_price + CEIL(minutes) * price_per_minute) AS revenue
    FROM completed_rents
    GROUP BY car_id, date_trunc('month', t2)
), usage_metrics AS (
    SELECT car_id, m, SUM(EXTRACT(EPOCH FROM (
               LEAST(t2, m + INTERVAL '1 month') - GREATEST(t1, m)
           ))) / 3600 AS hours
    FROM completed_rents
    CROSS JOIN LATERAL generate_series(
        date_trunc('month', t1),
        date_trunc('month', t2 - INTERVAL '1 microsecond'),
        INTERVAL '1 month'
    ) AS g(m)
    GROUP BY car_id, m
), monthly AS (
    SELECT c.car_id, c.brand, c.model, m, COALESCE(r.n, 0) AS n,
           COALESCE(u.hours, 0) AS hours, r.mean_minutes,
           COALESCE(r.revenue, 0) AS revenue,
           EXTRACT(EPOCH FROM (m + INTERVAL '1 month' - m)) / 3600 AS h
    FROM carsharing.car c CROSS JOIN months
    LEFT JOIN rent_metrics r USING (car_id, m)
    LEFT JOIN usage_metrics u USING (car_id, m)
)
SELECT car_id, brand, model, m::date AS month, n AS completed_rents,
       ROUND(hours, 2) AS usage_hours, ROUND(mean_minutes, 2) AS avg_minutes,
       ROUND(revenue, 2) AS estimated_revenue,
       ROUND(100 * hours / h, 2) AS calendar_utilization_pct,
       ROUND(revenue - LAG(revenue) OVER w, 2) AS revenue_change,
       ROUND(AVG(revenue) OVER (w ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 2)
           AS avg_revenue_3m,
       ROUND(revenue / h, 2) AS revenue_per_calendar_hour,
       DENSE_RANK() OVER (PARTITION BY brand, model, m
                          ORDER BY revenue / h DESC) AS model_rank
FROM monthly
WINDOW w AS (PARTITION BY car_id ORDER BY m)
ORDER BY m DESC, brand, model, model_rank, car_id;

WITH defect_metrics AS (
    SELECT i.car_id, COUNT(*) AS defects,
           COUNT(*) FILTER (WHERE r.rent_status = 'completed'
                             AND i.created_at >= r."end") AS after_rent
    FROM carsharing.defect d
    JOIN carsharing.car_inspection i USING (inspection_id)
    JOIN carsharing.rent r USING (rent_id)
    GROUP BY i.car_id
), cars_without_defects AS (
    SELECT c.car_id
    FROM carsharing.car c
    LEFT JOIN defect_metrics d ON d.car_id = c.car_id
    WHERE d.car_id IS NULL
), rent_metrics AS (
    SELECT b.car_id, COUNT(*) AS completed
    FROM carsharing.rent r
    JOIN carsharing.booking b USING (booking_id)
    WHERE r.rent_status = 'completed'
    GROUP BY b.car_id
), order_metrics AS (
    SELECT car_id, COUNT(*) AS orders,
           COUNT(*) FILTER (WHERE status = 'closed') AS closed
    FROM carsharing.service_order
    GROUP BY car_id
), repair_metrics AS (
    SELECT o.car_id, COUNT(*) AS jobs, SUM(j.cost) AS cost,
           COUNT(j.part_id) AS jobs_with_parts
    FROM carsharing.service_job j
    JOIN carsharing.service_order o USING (order_id)
    GROUP BY o.car_id
), car_metrics AS (
    SELECT c.car_id, c.plate_number, COALESCE(d.defects, 0) AS defects,
           COALESCE(d.after_rent, 0) AS after_rent,
           n.car_id IS NOT NULL AS no_registered_defects,
           COALESCE(r.completed, 0) AS completed_rents,
           COALESCE(o.orders, 0) AS total_orders,
           COALESCE(o.closed, 0) AS closed_orders,
           COALESCE(j.jobs, 0) AS jobs, COALESCE(j.cost, 0) AS repair_cost,
           COALESCE(j.jobs_with_parts, 0) AS jobs_with_parts,
           ROUND(100.0 * COALESCE(d.defects, 0) / NULLIF(r.completed, 0), 2)
               AS defects_per_100_rents
    FROM carsharing.car c
    LEFT JOIN defect_metrics d USING (car_id)
    LEFT JOIN cars_without_defects n USING (car_id)
    LEFT JOIN rent_metrics r USING (car_id)
    LEFT JOIN order_metrics o USING (car_id)
    LEFT JOIN repair_metrics j USING (car_id)
)
SELECT *, DENSE_RANK() OVER (ORDER BY defects_per_100_rents DESC NULLS LAST)
              AS frequency_rank,
       DENSE_RANK() OVER (ORDER BY repair_cost DESC) AS cost_rank
FROM car_metrics
ORDER BY frequency_rank, cost_rank, car_id;

WITH eligible_users AS (
    SELECT u.user_id
    FROM carsharing.users u
    JOIN carsharing.booking b ON b.user_id = u.user_id
    JOIN carsharing.car c ON c.car_id = b.car_id
    WHERE b.created_at <= CURRENT_TIMESTAMP
    GROUP BY u.user_id
    HAVING COUNT(b.booking_id) >= 5
), booking_monthly AS (
    SELECT b.user_id, date_trunc('month', b.created_at) AS m,
           COUNT(*) AS created_bookings,
           COUNT(*) FILTER (WHERE b.book_status = 'cancelled') AS cancelled,
           COUNT(r.rent_id) AS successful,
           AVG(EXTRACT(EPOCH FROM (r."start" - b.created_at)) / 60)
               FILTER (WHERE r."start" >= b.created_at) AS wait_minutes,
           100.0 * COUNT(r.rent_id) / COUNT(*) AS success_pct,
           100.0 * COUNT(*) FILTER (WHERE b.book_status = 'cancelled')
               / COUNT(*) AS cancellation_pct
    FROM carsharing.booking b
    LEFT JOIN carsharing.rent r USING (booking_id)
    WHERE b.created_at <= CURRENT_TIMESTAMP
    GROUP BY b.user_id, date_trunc('month', b.created_at)
), rent_sequence AS (
    SELECT b.user_id, r."start" AS t1,
           LAG(r."end") OVER (PARTITION BY b.car_id
                             ORDER BY r."start", r.rent_id) AS prev_end
    FROM carsharing.rent r JOIN carsharing.booking b USING (booking_id)
), idle_monthly AS (
    SELECT user_id, date_trunc('month', t1) AS m,
           AVG(EXTRACT(EPOCH FROM (t1 - prev_end)) / 60) AS idle_minutes
    FROM rent_sequence
    WHERE t1 >= prev_end
    GROUP BY user_id, date_trunc('month', t1)
)
SELECT a.user_id, u.first_name, u.last_name, a.m::date AS month,
       a.created_bookings, a.cancelled, a.successful,
       ROUND(a.wait_minutes, 2) AS wait_minutes,
       ROUND(a.success_pct, 2) AS success_pct,
       ROUND(a.cancellation_pct, 2) AS cancellation_pct,
       ROUND(i.idle_minutes, 2) AS idle_minutes,
       ROUND(a.success_pct - p.success_pct, 2) AS success_change_pp
FROM booking_monthly a
JOIN eligible_users e ON e.user_id = a.user_id
JOIN carsharing.users u ON u.user_id = a.user_id
LEFT JOIN booking_monthly p ON p.user_id = a.user_id
                           AND p.m = a.m - INTERVAL '1 month'
LEFT JOIN idle_monthly i ON i.user_id = a.user_id AND i.m = a.m
ORDER BY a.cancellation_pct DESC, a.created_bookings DESC, a.user_id, a.m DESC;

WITH rent_bills AS (
    SELECT b.user_id, r.rent_id, r."end" AS ts, t.base_price +
           CEIL(EXTRACT(EPOCH FROM (r."end" - r."start")) / 60)
               * t.price_per_minute AS amount
    FROM carsharing.rent r JOIN carsharing.booking b USING (booking_id)
    JOIN carsharing.rate t USING (rate_id)
    WHERE r.rent_status = 'completed' AND r."end" IS NOT NULL
), fine_bills AS (
    SELECT b.user_id, f.fine_id, f."date"::timestamptz AS ts, f.cost,
           f.defect_id IS NOT NULL AS damage
    FROM carsharing.fine f JOIN carsharing.rent r USING (rent_id)
    JOIN carsharing.booking b USING (booking_id)
), money_events(user_id, ts, rental, damage, other_fines, paid, refund) AS (
    SELECT user_id, ts, amount, 0, 0, 0::numeric, 0::numeric FROM rent_bills
    UNION ALL
    SELECT user_id, ts, 0, CASE WHEN damage THEN cost ELSE 0 END,
           CASE WHEN damage THEN 0 ELSE cost END, 0, 0 FROM fine_bills
    UNION ALL
    SELECT b.user_id, p.created_at, 0, 0, 0, b.amount, 0
    FROM carsharing.payment p JOIN rent_bills b USING (rent_id)
    WHERE p.status = 'paid' AND p.payment_type = 'rent'
    UNION ALL
    SELECT f.user_id, p.created_at, 0, 0, 0, f.cost, 0
    FROM carsharing.payment p JOIN fine_bills f USING (fine_id)
    WHERE p.status = 'paid' AND p.payment_type = 'fine'
    UNION ALL
    SELECT f.user_id, p.created_at, 0, 0, 0, 0, f.price
    FROM carsharing.payment p JOIN carsharing.refund f USING (refund_id)
    WHERE p.status = 'paid' AND p.payment_type = 'refund'
), monthly AS (
    SELECT user_id, date_trunc('month', ts) AS m, SUM(rental) AS rental,
           SUM(damage) AS damage, SUM(other_fines) AS other_fines,
           SUM(paid) AS paid, SUM(refund) AS refund
    FROM money_events GROUP BY user_id, date_trunc('month', ts)
), bounds AS (
    SELECT user_id, MIN(m) AS lo, MAX(m) AS hi FROM monthly GROUP BY user_id
), grid AS (
    SELECT user_id, m FROM bounds
    CROSS JOIN LATERAL generate_series(lo, hi, INTERVAL '1 month') g(m)
), filled AS (
    SELECT g.user_id, g.m, COALESCE(rental, 0) AS rental,
           COALESCE(damage, 0) AS damage, COALESCE(other_fines, 0) AS other_fines,
           COALESCE(paid, 0) AS paid, COALESCE(refund, 0) AS refund
    FROM grid g LEFT JOIN monthly USING (user_id, m)
), changes AS (
    SELECT *, rental + damage + other_fines - paid - refund AS monthly_debt_change,
           ROUND(100 * (damage + other_fines)
                 / NULLIF(rental + damage + other_fines, 0), 2) AS fine_share_pct
    FROM filled
), balances AS (
    SELECT *, SUM(monthly_debt_change) OVER (
               PARTITION BY user_id ORDER BY m
               ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS debt,
           LAG(monthly_debt_change) OVER (PARTITION BY user_id ORDER BY m)
               AS prev_change
    FROM changes
), metrics AS (
    SELECT *, ROUND(AVG(debt) OVER (PARTITION BY user_id ORDER BY m
                    ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 2) AS avg_debt_3m
    FROM balances
)
SELECT user_id, u.first_name, u.last_name, m::date AS month, rental, damage,
       other_fines, paid, refund, monthly_debt_change, debt,
       monthly_debt_change - prev_change AS change_vs_previous_month,
       fine_share_pct, avg_debt_3m
FROM metrics JOIN carsharing.users u USING (user_id)
WHERE debt > 0
ORDER BY debt DESC, user_id, m;

WITH rental_events AS (
    SELECT c.area_id, date_trunc('month', r."start") AS m,
           1::bigint AS started_count, 0::bigint AS completed_count,
           NULL::numeric AS duration_minutes, 0::numeric AS estimated_revenue
    FROM carsharing.rent r JOIN carsharing.booking b USING (booking_id)
    JOIN carsharing.car c USING (car_id)
    UNION ALL
    SELECT c.area_id, date_trunc('month', r."end"), 0, 1,
           EXTRACT(EPOCH FROM (r."end" - r."start")) / 60,
           t.base_price + CEIL(EXTRACT(EPOCH FROM (r."end" - r."start")) / 60)
               * t.price_per_minute
    FROM carsharing.rent r JOIN carsharing.booking b USING (booking_id)
    JOIN carsharing.car c USING (car_id)
    JOIN carsharing.rate t USING (rate_id)
    WHERE r.rent_status = 'completed' AND r."end" IS NOT NULL
), monthly_stats AS (
    SELECT area_id, m, SUM(started_count) AS started_rents,
           SUM(completed_count) AS completed_rents,
           AVG(duration_minutes) AS avg_minutes,
           SUM(estimated_revenue) AS estimated_revenue
    FROM rental_events GROUP BY area_id, m
), months AS (
    SELECT generate_series(MIN(m), MAX(m), INTERVAL '1 month') AS m
    FROM monthly_stats
), area_list AS (
    SELECT area_id, name FROM carsharing.operating_area
    UNION ALL
    SELECT NULL::bigint, 'Без зоны'
    WHERE EXISTS (SELECT 1 FROM carsharing.car WHERE area_id IS NULL)
), filled AS (
    SELECT a.area_id, a.name, g.m, COALESCE(s.started_rents, 0) AS started,
           COALESCE(s.completed_rents, 0) AS completed,
           ROUND(s.avg_minutes, 2) AS avg_minutes,
           COALESCE(s.estimated_revenue, 0) AS revenue
    FROM area_list a CROSS JOIN months g
    LEFT JOIN monthly_stats s
        ON s.area_id IS NOT DISTINCT FROM a.area_id AND s.m = g.m
)
SELECT area_id, name, m::date AS month, started, completed, avg_minutes,
       ROUND(revenue, 2) AS estimated_revenue,
       started - LAG(started) OVER w AS start_change,
       ROUND(AVG(started) OVER (w ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 2)
           AS avg_starts_3m,
       DENSE_RANK() OVER (PARTITION BY m ORDER BY started DESC) AS started_rank
FROM filled
WINDOW w AS (PARTITION BY area_id ORDER BY m)
ORDER BY m DESC, started_rank, name;
