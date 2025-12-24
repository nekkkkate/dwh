-- Создание расширения dblink для записи данных в удаленную базу
CREATE EXTENSION IF NOT EXISTS dblink;

CREATE OR REPLACE PROCEDURE dwh.restore_branch_data(
    p_branch_name VARCHAR(100),
    p_date_from TIMESTAMPTZ,
    p_date_to TIMESTAMPTZ
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_branch_key INT;
    v_db_name VARCHAR(50);
    v_conn_str TEXT;
    v_sql TEXT;
    v_dwh_conn_str TEXT := 'host=postgres port=5432 dbname=dw_retail user=postgres password=password';
    v_rec RECORD;
BEGIN
    -- Определяем branch_key и database_name по имени филиала
    SELECT branch_key, database_name INTO v_branch_key, v_db_name
    FROM dwh.dim_branch
    WHERE branch_name = p_branch_name;
    
    IF v_branch_key IS NULL THEN
        RAISE EXCEPTION 'Филиал с именем % не найден', p_branch_name;
    END IF;
    
    -- Строка подключения для dblink (подключение к базе филиала)
    v_conn_str := format('host=postgres port=5432 dbname=%s user=postgres password=password', v_db_name);
    
    RAISE NOTICE 'Начало восстановления данных для филиала: % (период: % - %)', 
        p_branch_name, p_date_from, p_date_to;
    
    -- 1. Восстановление customers из DWH в филиал
    RAISE NOTICE 'Восстановление клиентов...';
    FOR v_rec IN 
        SELECT customer_uid, customer_name, load_date
        FROM dwh.dim_customer
        WHERE source_system = p_branch_name AND is_current = true
    LOOP
        v_sql := format('
            INSERT INTO customer (customer_uid, customer_name, modified_date)
            SELECT %L::UUID, %L, %L::TIMESTAMPTZ
            WHERE NOT EXISTS (SELECT 1 FROM customer WHERE customer_uid = %L::UUID)',
            v_rec.customer_uid, v_rec.customer_name, v_rec.load_date, v_rec.customer_uid
        );
        PERFORM dblink_exec(v_conn_str, v_sql, false);
    END LOOP;
    
    -- 2. Восстановление categories из DWH в филиал
    RAISE NOTICE 'Восстановление категорий...';
    FOR v_rec IN 
        SELECT category_uid, category_name, load_date
        FROM dwh.dim_category
        WHERE source_system = p_branch_name AND is_current = true
    LOOP
        v_sql := format('
            INSERT INTO category (category_uid, category_name, modified_date)
            SELECT %L::UUID, %L, %L::TIMESTAMPTZ
            WHERE NOT EXISTS (SELECT 1 FROM category WHERE category_uid = %L::UUID)',
            v_rec.category_uid, v_rec.category_name, v_rec.load_date, v_rec.category_uid
        );
        PERFORM dblink_exec(v_conn_str, v_sql, false);
    END LOOP;
    
    -- 3. Восстановление products из DWH в филиал
    RAISE NOTICE 'Восстановление продуктов...';
    FOR v_rec IN 
        SELECT 
            dp.product_uid,
            dp.sku,
            dp.product_name,
            COALESCE(AVG(fs.unit_price), 0) as avg_price,
            dp.load_date
        FROM dwh.dim_product dp
        LEFT JOIN dwh.fact_sales fs ON fs.product_key = dp.product_key 
            AND fs.source_system = p_branch_name
        WHERE dp.source_system = p_branch_name AND dp.is_current = true
        GROUP BY dp.product_uid, dp.sku, dp.product_name, dp.load_date
    LOOP
        v_sql := format('
            INSERT INTO product (product_uid, sku, product_name, price, modified_date)
            SELECT %L::UUID, %L, %L, %s::NUMERIC, %L::TIMESTAMPTZ
            WHERE NOT EXISTS (SELECT 1 FROM product WHERE product_uid = %L::UUID)',
            v_rec.product_uid, v_rec.sku, v_rec.product_name, v_rec.avg_price, 
            v_rec.load_date, v_rec.product_uid
        );
        PERFORM dblink_exec(v_conn_str, v_sql, false);
    END LOOP;
    
    -- 4. Восстановление product_category связей
    RAISE NOTICE 'Восстановление связей продукт-категория...';
    FOR v_rec IN 
        SELECT 
            dp.product_uid,
            dc.category_uid,
            dpc.source_uid,
            dpc.load_date
        FROM dwh.dim_product_category dpc
        JOIN dwh.dim_product dp ON dp.product_key = dpc.product_key
        JOIN dwh.dim_category dc ON dc.category_key = dpc.category_key
        WHERE dp.source_system = p_branch_name AND dp.is_current = true
            AND dc.source_system = p_branch_name AND dc.is_current = true
    LOOP
        v_sql := format('
            INSERT INTO product_category (product_id, category_id, uid_product_category, modified_date)
            SELECT p.id, c.id, %L::UUID, %L::TIMESTAMPTZ
            FROM product p, category c
            WHERE p.product_uid = %L::UUID AND c.category_uid = %L::UUID
                AND NOT EXISTS (
                    SELECT 1 FROM product_category pc WHERE pc.uid_product_category = %L::UUID
                )',
            v_rec.source_uid, v_rec.load_date, v_rec.product_uid, 
            v_rec.category_uid, v_rec.source_uid
        );
        PERFORM dblink_exec(v_conn_str, v_sql, false);
    END LOOP;
    
    -- 5. Восстановление продаж (sale) за указанный период
    RAISE NOTICE 'Восстановление продаж за период % - %...', p_date_from, p_date_to;
    FOR v_rec IN 
        SELECT DISTINCT 
            fs.sale_uid,
            fs.sale_date,
            dc.customer_uid,
            COALESCE((
                SELECT SUM(si.quantity * si.unit_price)
                FROM dwh.fact_sales si
                WHERE si.sale_uid = fs.sale_uid
            ), 0) as in_total,
            fs.load_date
        FROM dwh.fact_sales fs
        JOIN dwh.dim_customer dc ON dc.customer_key = fs.customer_key
        WHERE fs.branch_key = v_branch_key
            AND fs.source_system = p_branch_name
            AND fs.sale_date >= p_date_from
            AND fs.sale_date <= p_date_to
    LOOP
        v_sql := format('
            INSERT INTO sale (customer_id, sale_date, sale_uid, in_total, modified_date)
            SELECT c.id, %L::TIMESTAMPTZ, %L::UUID, %s::NUMERIC, %L::TIMESTAMPTZ
            FROM customer c
            WHERE c.customer_uid = %L::UUID
                AND NOT EXISTS (SELECT 1 FROM sale WHERE sale_uid = %L::UUID)',
            v_rec.sale_date, v_rec.sale_uid, v_rec.in_total, v_rec.load_date,
            v_rec.customer_uid, v_rec.sale_uid
        );
        PERFORM dblink_exec(v_conn_str, v_sql, false);
    END LOOP;
    
    -- 6. Восстановление позиций продаж (sale_item) за указанный период
    RAISE NOTICE 'Восстановление позиций продаж...';
    FOR v_rec IN 
        SELECT 
            fs.sale_item_uid,
            fs.sale_uid,
            dp.product_uid,
            fs.quantity,
            fs.unit_price,
            fs.load_date
        FROM dwh.fact_sales fs
        JOIN dwh.dim_product dp ON dp.product_key = fs.product_key
        WHERE fs.branch_key = v_branch_key
            AND fs.source_system = p_branch_name
            AND fs.sale_date >= p_date_from
            AND fs.sale_date <= p_date_to
    LOOP
        v_sql := format('
            INSERT INTO sale_item (sale_id, product_id, quantity, unit_price, sale_item_uid, modified_date)
            SELECT s.id, p.id, %s, %s::NUMERIC, %L::UUID, %L::TIMESTAMPTZ
            FROM sale s, product p
            WHERE s.sale_uid = %L::UUID AND p.product_uid = %L::UUID
                AND NOT EXISTS (
                    SELECT 1 FROM sale_item si WHERE si.sale_item_uid = %L::UUID
                )',
            v_rec.quantity, v_rec.unit_price, v_rec.sale_item_uid, v_rec.load_date,
            v_rec.sale_uid, v_rec.product_uid, v_rec.sale_item_uid
        );
        PERFORM dblink_exec(v_conn_str, v_sql, false);
    END LOOP;
    
    -- 7. Обновление in_total для всех продаж на основе суммы позиций
    RAISE NOTICE 'Обновление итоговых сумм продаж...';
    v_sql := 'UPDATE sale s
              SET in_total = COALESCE((SELECT SUM(si.line_total) FROM sale_item si WHERE si.sale_id = s.id), 0),
                  modified_date = now()
              WHERE EXISTS (SELECT 1 FROM sale_item si WHERE si.sale_id = s.id)';
    PERFORM dblink_exec(v_conn_str, v_sql, false);
    
    RAISE NOTICE 'Восстановление данных завершено для филиала: %', p_branch_name;
END;
$$;
