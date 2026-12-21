SELECT 'users' AS table_name, count(*) AS row_count FROM carsharing.users
UNION ALL SELECT 'user_document', count(*) FROM carsharing.user_document
UNION ALL SELECT 'operating_area', count(*) FROM carsharing.operating_area
UNION ALL SELECT 'car', count(*) FROM carsharing.car
UNION ALL SELECT 'rate', count(*) FROM carsharing.rate
UNION ALL SELECT 'booking', count(*) FROM carsharing.booking
UNION ALL SELECT 'rent', count(*) FROM carsharing.rent
UNION ALL SELECT 'car_inspection', count(*) FROM carsharing.car_inspection
UNION ALL SELECT 'defect', count(*) FROM carsharing.defect
UNION ALL SELECT 'defect_photo', count(*) FROM carsharing.defect_photo
UNION ALL SELECT 'payment', count(*) FROM carsharing.payment
UNION ALL SELECT 'refund', count(*) FROM carsharing.refund
UNION ALL SELECT 'fine', count(*) FROM carsharing.fine
UNION ALL SELECT 'service', count(*) FROM carsharing.service
UNION ALL SELECT 'service_order', count(*) FROM carsharing.service_order
UNION ALL SELECT 'service_job', count(*) FROM carsharing.service_job
UNION ALL SELECT 'spare_part', count(*) FROM carsharing.spare_part
ORDER BY table_name;

SELECT
  (SELECT count(*)
   FROM carsharing.car_inspection i
   JOIN carsharing.rent r ON r.rent_id = i.rent_id
   JOIN carsharing.booking b ON b.booking_id = r.booking_id
   WHERE i.car_id <> b.car_id) AS inspection_car_mismatch,
  (SELECT count(*)
   FROM carsharing.fine f
   JOIN carsharing.defect d ON d.defect_id = f.defect_id
   JOIN carsharing.car_inspection i ON i.inspection_id = d.inspection_id
   WHERE f.rent_id <> i.rent_id) AS fine_rent_mismatch,
  (SELECT count(*)
   FROM carsharing.service_job j
   JOIN carsharing.service_order o ON o.order_id = j.order_id
   JOIN carsharing.defect d ON d.defect_id = j.defect_id
   JOIN carsharing.car_inspection i ON i.inspection_id = d.inspection_id
   WHERE o.car_id <> i.car_id) AS service_car_mismatch,
  (SELECT count(*)
   FROM carsharing.booking b
   LEFT JOIN carsharing.rent r ON r.booking_id = b.booking_id
   WHERE b.book_status = 'completed' AND r.rent_id IS NULL) AS completed_without_rent;
