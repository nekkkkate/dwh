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
    v_sql := format('
        INSERT INTO customer (customer_uid, customer_name, modified_date)
        SELECT 
            customer_uid,
            customer_name,
            load_date
        FROM dblink(%L, 
            ''SELECT customer_uid, customer_name, load_date 
              FROM dwh.dim_customer 
              WHERE source_system = ''''%s'''' AND is_current = true''
        ) AS t(customer_uid UUID, customer_name VARCHAR(100), load_date TIMESTAMPTZ)
        WHERE NOT EXISTS (
            SELECT 1 FROM customer c WHERE c.customer_uid = t.customer_uid
        )',
        v_dwh_conn_str, p_branch_name
    );
    PERFORM dblink_exec(v_conn_str, v_sql, false);
    
    -- 2. Восстановление categories из DWH в филиал
    RAISE NOTICE 'Восстановление категорий...';
    v_sql := format('
        INSERT INTO category (category_uid, category_name, modified_date)
        SELECT 
            category_uid,
            category_name,
            load_date
        FROM dblink(%L, 
            ''SELECT category_uid, category_name, load_date 
              FROM dwh.dim_category 
              WHERE source_system = ''''%s'''' AND is_current = true''
        ) AS t(category_uid UUID, category_name VARCHAR(100), load_date TIMESTAMPTZ)
        WHERE NOT EXISTS (
            SELECT 1 FROM category c WHERE c.category_uid = t.category_uid
        )',
        v_dwh_conn_str, p_branch_name
    );
    PERFORM dblink_exec(v_conn_str, v_sql, false);
    
    -- 3. Восстановление products из DWH в филиал
    RAISE NOTICE 'Восстановление продуктов...';
    v_sql := format('
        INSERT INTO product (product_uid, sku, product_name, price, modified_date)
        SELECT 
            product_uid,
            sku,
            product_name,
            COALESCE(avg_price, 0) as price,
            load_date
        FROM dblink(%L, 
            ''SELECT dp.product_uid, dp.sku, dp.product_name, 
                    COALESCE(AVG(fs.unit_price), 0) as avg_price, dp.load_date
              FROM dwh.dim_product dp
              LEFT JOIN dwh.fact_sales fs ON fs.product_key = dp.product_key 
                  AND fs.source_system = ''''%s''''
              WHERE dp.source_system = ''''%s'''' AND dp.is_current = true
              GROUP BY dp.product_uid, dp.sku, dp.product_name, dp.load_date''
        ) AS t(product_uid UUID, sku TEXT, product_name VARCHAR(100), avg_price NUMERIC, load_date TIMESTAMPTZ)
        WHERE NOT EXISTS (
            SELECT 1 FROM product p WHERE p.product_uid = t.product_uid
        )',
        v_dwh_conn_str, p_branch_name, p_branch_name
    );
    PERFORM dblink_exec(v_conn_str, v_sql, false);
    
    -- 4. Восстановление product_category связей
    RAISE NOTICE 'Восстановление связей продукт-категория...';
    v_sql := format('
        INSERT INTO product_category (product_id, category_id, uid_product_category, modified_date)
        SELECT 
            p.id as product_id,
            c.id as category_id,
            source_uid,
            load_date
        FROM dblink(%L, 
            ''SELECT dp.product_uid, dc.category_uid, dpc.source_uid, dpc.load_date
              FROM dwh.dim_product_category dpc
              JOIN dwh.dim_product dp ON dp.product_key = dpc.product_key
              JOIN dwh.dim_category dc ON dc.category_key = dpc.category_key
              WHERE dp.source_system = ''''%s'''' AND dp.is_current = true
                AND dc.source_system = ''''%s'''' AND dc.is_current = true''
        ) AS t(product_uid UUID, category_uid UUID, source_uid UUID, load_date TIMESTAMPTZ)
        JOIN product p ON p.product_uid = t.product_uid
        JOIN category c ON c.category_uid = t.category_uid
        WHERE NOT EXISTS (
            SELECT 1 FROM product_category pc WHERE pc.uid_product_category = t.source_uid
        )',
        v_dwh_conn_str, p_branch_name, p_branch_name
    );
    PERFORM dblink_exec(v_conn_str, v_sql, false);
    
    -- 5. Восстановление продаж (sale) за указанный период
    RAISE NOTICE 'Восстановление продаж за период % - %...', p_date_from, p_date_to;
    v_sql := format('
        INSERT INTO sale (customer_id, sale_date, sale_uid, in_total, modified_date)
        SELECT 
            c.id as customer_id,
            sale_date,
            sale_uid,
            COALESCE(in_total, 0) as in_total,
            load_date
        FROM dblink(%L, 
            ''SELECT DISTINCT fs.sale_uid, fs.sale_date, dc.customer_uid,
                    (SELECT SUM(si.quantity * si.unit_price)
                     FROM dwh.fact_sales si
                     WHERE si.sale_uid = fs.sale_uid) as in_total,
                    fs.load_date
              FROM dwh.fact_sales fs
              JOIN dwh.dim_customer dc ON dc.customer_key = fs.customer_key
              WHERE fs.branch_key = %s
                AND fs.source_system = ''''%s''''
                AND fs.sale_date >= ''''%s''''::timestamptz
                AND fs.sale_date <= ''''%s''''::timestamptz''
        ) AS t(sale_uid UUID, sale_date TIMESTAMPTZ, customer_uid UUID, in_total NUMERIC, load_date TIMESTAMPTZ)
        JOIN customer c ON c.customer_uid = t.customer_uid
        WHERE NOT EXISTS (
            SELECT 1 FROM sale s WHERE s.sale_uid = t.sale_uid
        )',
        v_dwh_conn_str, v_branch_key, p_branch_name, p_date_from, p_date_to
    );
    PERFORM dblink_exec(v_conn_str, v_sql, false);
    
    -- 6. Восстановление позиций продаж (sale_item) за указанный период
    RAISE NOTICE 'Восстановление позиций продаж...';
    v_sql := format('
        INSERT INTO sale_item (sale_id, product_id, quantity, unit_price, sale_item_uid, modified_date)
        SELECT 
            s.id as sale_id,
            p.id as product_id,
            quantity,
            unit_price,
            sale_item_uid,
            load_date
        FROM dblink(%L, 
            ''SELECT fs.sale_item_uid, fs.sale_uid, dp.product_uid, 
                    fs.quantity, fs.unit_price, fs.load_date
              FROM dwh.fact_sales fs
              JOIN dwh.dim_product dp ON dp.product_key = fs.product_key
              WHERE fs.branch_key = %s
                AND fs.source_system = ''''%s''''
                AND fs.sale_date >= ''''%s''''::timestamptz
                AND fs.sale_date <= ''''%s''''::timestamptz''
        ) AS t(sale_item_uid UUID, sale_uid UUID, product_uid UUID, quantity INT, unit_price NUMERIC, load_date TIMESTAMPTZ)
        JOIN sale s ON s.sale_uid = t.sale_uid
        JOIN product p ON p.product_uid = t.product_uid
        WHERE NOT EXISTS (
            SELECT 1 FROM sale_item si WHERE si.sale_item_uid = t.sale_item_uid
        )',
        v_dwh_conn_str, v_branch_key, p_branch_name, p_date_from, p_date_to
    );
    PERFORM dblink_exec(v_conn_str, v_sql, false);
    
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
