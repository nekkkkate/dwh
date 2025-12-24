SET search_path TO mart;

-- Удаляем старые объекты если существуют
DROP FUNCTION IF EXISTS get_mart_statistics();
DROP PROCEDURE IF EXISTS load_weekly_sales_from_dwh(DATE, DATE);
DROP PROCEDURE IF EXISTS populate_week_calendar(DATE, DATE);
DROP FUNCTION IF EXISTS check_data_quality(DATE, DATE);
DROP PROCEDURE IF EXISTS rebuild_mart(DATE, DATE);
DROP PROCEDURE IF EXISTS refresh_mart(INTEGER);

-- Функция для получения статистики витрины
CREATE OR REPLACE FUNCTION get_mart_statistics()
RETURNS TABLE(
    total_weeks INTEGER,
    total_branches INTEGER,
    total_products INTEGER,
    total_records BIGINT,
    last_update TIMESTAMPTZ,
    min_week_start DATE,
    max_week_end DATE
)
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN QUERY
    SELECT
        (SELECT COUNT(*) FROM mart.dim_week)::INTEGER as total_weeks,
        (SELECT COUNT(DISTINCT branch_key) FROM mart.fact_weekly_sales)::INTEGER as total_branches,
        (SELECT COUNT(DISTINCT product_key) FROM mart.fact_weekly_sales)::INTEGER as total_products,
        (SELECT COUNT(*) FROM mart.fact_weekly_sales) as total_records,
        (SELECT MAX(fws.last_update) FROM mart.fact_weekly_sales fws) as last_update,
        (SELECT MIN(dw.week_start_date) FROM mart.fact_weekly_sales fws
         JOIN mart.dim_week dw ON fws.week_key = dw.week_key) as min_week_start,
        (SELECT MAX(dw.week_end_date) FROM mart.fact_weekly_sales fws
         JOIN mart.dim_week dw ON fws.week_key = dw.week_key) as max_week_end;
END;
$$;

-- Процедура для заполнения календаря недель
CREATE OR REPLACE PROCEDURE populate_week_calendar(
    p_start_date DATE DEFAULT NULL,
    p_end_date DATE DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_current_date DATE;
    v_week_start DATE;
    v_week_end DATE;
    v_year INT;
    v_iso_week INT;
    v_week_key INT;
    v_weeks_added INT := 0;
BEGIN
    -- Устанавливаем границы по умолчанию
    IF p_start_date IS NULL THEN
        p_start_date := CURRENT_DATE - INTERVAL '2 years';
    END IF;

    IF p_end_date IS NULL THEN
        p_end_date := CURRENT_DATE + INTERVAL '2 years';
    END IF;

    RAISE NOTICE 'Заполнение календаря недель с % по %', p_start_date, p_end_date;

    -- Находим начало недели (понедельник)
    v_week_start := p_start_date - EXTRACT(ISODOW FROM p_start_date)::INT + 1;

    IF EXTRACT(ISODOW FROM p_start_date) = 1 THEN
        v_week_start := p_start_date;
    END IF;

    -- Заполняем недели
    WHILE v_week_start <= p_end_date LOOP
        v_week_end := v_week_start + 6;
        v_year := EXTRACT(YEAR FROM v_week_start);
        v_iso_week := EXTRACT(WEEK FROM v_week_start);
        v_week_key := (v_year * 100) + v_iso_week;

        INSERT INTO mart.dim_week (
            week_key,
            week_start_date,
            week_end_date,
            year,
            iso_week,
            load_date
        )
        VALUES (
            v_week_key,
            v_week_start,
            v_week_end,
            v_year,
            v_iso_week,
            CURRENT_TIMESTAMP
        )
        ON CONFLICT (week_key) DO UPDATE SET
            week_start_date = EXCLUDED.week_start_date,
            week_end_date = EXCLUDED.week_end_date,
            year = EXCLUDED.year,
            iso_week = EXCLUDED.iso_week,
            load_date = CURRENT_TIMESTAMP;

        v_week_start := v_week_start + 7;
        v_weeks_added := v_weeks_added + 1;
    END LOOP;

    RAISE NOTICE 'Календарь недель заполнен. Добавлено/обновлено недель: %', v_weeks_added;
END;
$$;

-- Функция для проверки качества данных
CREATE OR REPLACE FUNCTION check_data_quality(
    p_start_date DATE DEFAULT NULL,
    p_end_date DATE DEFAULT NULL
)
RETURNS TABLE(
    table_name TEXT,
    record_count BIGINT,
    min_date TIMESTAMPTZ,
    max_date TIMESTAMPTZ,
    period_record_count BIGINT
)
LANGUAGE plpgsql
AS $$
BEGIN
    RETURN QUERY
    SELECT
        'dwh.fact_sales'::TEXT,
        COUNT(*),
        MIN(sale_date),
        MAX(sale_date),
        COUNT(*) FILTER (WHERE sale_date::DATE BETWEEN
            COALESCE(p_start_date, MIN(sale_date::DATE)) AND
            COALESCE(p_end_date, MAX(sale_date::DATE)))
    FROM dwh.fact_sales;

    RETURN QUERY
    SELECT
        'mart.dim_week'::TEXT,
        COUNT(*),
        MIN(week_start_date)::TIMESTAMPTZ,
        MAX(week_end_date)::TIMESTAMPTZ,
        COUNT(*) FILTER (WHERE week_start_date >=
            COALESCE(p_start_date, MIN(week_start_date)) AND
            week_end_date <= COALESCE(p_end_date, MAX(week_end_date)))
    FROM mart.dim_week;

    RETURN QUERY
    SELECT
        'mart.fact_weekly_sales'::TEXT,
        COUNT(*),
        MIN(dw.week_start_date)::TIMESTAMPTZ,
        MAX(dw.week_end_date)::TIMESTAMPTZ,
        COUNT(*) FILTER (WHERE dw.week_start_date >=
            COALESCE(p_start_date, MIN(dw.week_start_date)) AND
            dw.week_end_date <= COALESCE(p_end_date, MAX(dw.week_end_date)))
    FROM mart.fact_weekly_sales fws
    JOIN mart.dim_week dw ON fws.week_key = dw.week_key;
END;
$$;

-- Процедура для загрузки данных за указанный период
CREATE OR REPLACE PROCEDURE load_weekly_sales_from_dwh(
    p_start_date DATE DEFAULT NULL,
    p_end_date DATE DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_records_processed INTEGER;
    v_weeks_processed INTEGER;
    v_fact_sales_count BIGINT;
    v_dim_week_count BIGINT;
    v_actual_start_date DATE;
    v_actual_end_date DATE;
BEGIN
    SELECT COUNT(*) INTO v_fact_sales_count FROM dwh.fact_sales;
    SELECT COUNT(*) INTO v_dim_week_count FROM mart.dim_week;

    RAISE NOTICE 'Проверка данных: fact_sales records: %, dim_week records: %',
        v_fact_sales_count, v_dim_week_count;

    -- Определяем период загрузки
    IF p_start_date IS NULL THEN
        SELECT MIN(sale_date::DATE) INTO v_actual_start_date
        FROM dwh.fact_sales;

        IF v_actual_start_date IS NULL THEN
            v_actual_start_date := CURRENT_DATE - INTERVAL '90 days';
        END IF;
    ELSE
        v_actual_start_date := p_start_date;
    END IF;

    IF p_end_date IS NULL THEN
        SELECT MAX(sale_date::DATE) INTO v_actual_end_date
        FROM dwh.fact_sales;

        IF v_actual_end_date IS NULL THEN
            v_actual_end_date := CURRENT_DATE;
        END IF;
    ELSE
        v_actual_end_date := p_end_date;
    END IF;

    -- Расширяем период для корректной группировки по неделям
    v_actual_start_date := v_actual_start_date - INTERVAL '7 days';
    v_actual_end_date := v_actual_end_date + INTERVAL '7 days';

    RAISE NOTICE 'Начало загрузки данных за период с % по %',
        v_actual_start_date, v_actual_end_date;

    -- Проверяем наличие данных в календаре недель
    PERFORM 1 FROM mart.dim_week
    WHERE week_start_date <= v_actual_end_date
      AND week_end_date >= v_actual_start_date
    LIMIT 1;

    IF NOT FOUND THEN
        RAISE NOTICE 'Данные в dim_week отсутствуют для указанного периода. Заполняем календарь...';
        CALL mart.populate_week_calendar(v_actual_start_date, v_actual_end_date);
    END IF;

    -- Очищаем старые данные за период
    DELETE FROM mart.fact_weekly_sales fws
    USING mart.dim_week dw
    WHERE fws.week_key = dw.week_key
      AND dw.week_start_date >= v_actual_start_date
      AND dw.week_end_date <= v_actual_end_date;

    GET DIAGNOSTICS v_records_processed = ROW_COUNT;
    RAISE NOTICE 'Удалено старых записей за период: %', v_records_processed;

    -- Загружаем агрегированные данные
    WITH weekly_sales AS (
        SELECT
            dw.week_key,
            fs.branch_key,
            fs.product_key,
            SUM(fs.quantity) as total_quantity,
            SUM(fs.line_total) as total_revenue,
            COUNT(DISTINCT fs.sale_key) as sales_count
        FROM dwh.fact_sales fs
        JOIN mart.dim_week dw ON fs.sale_date::date BETWEEN dw.week_start_date AND dw.week_end_date
        WHERE fs.sale_date::date BETWEEN v_actual_start_date AND v_actual_end_date
        GROUP BY
            dw.week_key,
            fs.branch_key,
            fs.product_key
        HAVING SUM(fs.quantity) > 0  -- Исключаем пустые записи
    )
    INSERT INTO mart.fact_weekly_sales (
        week_key,
        branch_key,
        product_key,
        total_quantity,
        total_revenue,
        sales_count,
        last_update
    )
    SELECT
        week_key,
        branch_key,
        product_key,
        total_quantity,
        total_revenue,
        sales_count,
        CURRENT_TIMESTAMP
    FROM weekly_sales;

    GET DIAGNOSTICS v_records_processed = ROW_COUNT;

    -- Подсчитываем количество затронутых недель
    SELECT COUNT(DISTINCT fws.week_key) INTO v_weeks_processed
    FROM mart.fact_weekly_sales fws
    JOIN mart.dim_week dw ON fws.week_key = dw.week_key
    WHERE dw.week_start_date >= v_actual_start_date
      AND dw.week_end_date <= v_actual_end_date;

    RAISE NOTICE 'Загрузка завершена. Добавлено записей: %, затронуто недель: %',
        v_records_processed, v_weeks_processed;
END;
$$;

-- Процедура для полной перезагрузки витрины за указанный период
CREATE OR REPLACE PROCEDURE rebuild_mart(
    p_start_date DATE DEFAULT NULL,
    p_end_date DATE DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_stats RECORD;
    v_deleted_rows INTEGER;
    v_actual_start_date DATE;
    v_actual_end_date DATE;
BEGIN
    RAISE NOTICE '=== ПЕРЕЗАГРУЗКА ВИТРИНЫ ДАННЫХ ===';

    -- Определяем период перезагрузки
    IF p_start_date IS NULL THEN
        SELECT MIN(sale_date::DATE) INTO v_actual_start_date
        FROM dwh.fact_sales;

        IF v_actual_start_date IS NULL THEN
            v_actual_start_date := CURRENT_DATE - INTERVAL '90 days';
        END IF;
    ELSE
        v_actual_start_date := p_start_date;
    END IF;

    IF p_end_date IS NULL THEN
        SELECT MAX(sale_date::DATE) INTO v_actual_end_date
        FROM dwh.fact_sales;

        IF v_actual_end_date IS NULL THEN
            v_actual_end_date := CURRENT_DATE;
        END IF;
    ELSE
        v_actual_end_date := p_end_date;
    END IF;

    RAISE NOTICE 'Период перезагрузки: с % по %', v_actual_start_date, v_actual_end_date;

    -- Расширяем период для страховки
    v_actual_start_date := v_actual_start_date - INTERVAL '14 days';
    v_actual_end_date := v_actual_end_date + INTERVAL '14 days';

    RAISE NOTICE '1. Проверка качества данных...';
    PERFORM * FROM mart.check_data_quality(v_actual_start_date, v_actual_end_date);

    RAISE NOTICE '2. Очистка данных витрины за указанный период...';
    DELETE FROM mart.fact_weekly_sales fws
    USING mart.dim_week dw
    WHERE fws.week_key = dw.week_key
      AND dw.week_start_date >= v_actual_start_date
      AND dw.week_end_date <= v_actual_end_date;

    GET DIAGNOSTICS v_deleted_rows = ROW_COUNT;
    RAISE NOTICE '   Удалено записей: %', v_deleted_rows;

    RAISE NOTICE '3. Обновление календаря недель для периода...';
    CALL mart.populate_week_calendar(v_actual_start_date, v_actual_end_date);

    RAISE NOTICE '4. Загрузка данных в витрину...';
    CALL mart.load_weekly_sales_from_dwh(v_actual_start_date, v_actual_end_date);

    RAISE NOTICE '5. Финальная статистика...';
    SELECT * INTO v_stats FROM mart.get_mart_statistics();

    RAISE NOTICE '  - Недель в календаре: %', v_stats.total_weeks;
    RAISE NOTICE '  - Филиалов: %', v_stats.total_branches;
    RAISE NOTICE '  - Товаров: %', v_stats.total_products;
    RAISE NOTICE '  - Записей в фактах: %', v_stats.total_records;
    RAISE NOTICE '  - Период данных: с % по %', v_stats.min_week_start, v_stats.max_week_end;
    RAISE NOTICE '  - Последнее обновление: %', v_stats.last_update;

    RAISE NOTICE 'ПЕРЕЗАГРУЗКА ЗАВЕРШЕНА ';
END;
$$;

-- Процедура для инкрементального обновления витрины
CREATE OR REPLACE PROCEDURE refresh_mart(
    p_days_back INTEGER DEFAULT 7
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_start_date DATE;
    v_end_date DATE;
    v_stats RECORD;
BEGIN
    RAISE NOTICE 'ИНКРЕМЕНТАЛЬНОЕ ОБНОВЛЕНИЕ ВИТРИНЫ ';

    -- Определяем период обновления
    v_start_date := CURRENT_DATE - (p_days_back + 7);
    v_end_date := CURRENT_DATE + 7;

    RAISE NOTICE 'Период обновления: с % по %', v_start_date, v_end_date;

    RAISE NOTICE '1. Проверка и обновление календаря недель...';
    CALL mart.populate_week_calendar(v_start_date, v_end_date);

    RAISE NOTICE '2. Обновление данных витрины...';
    CALL mart.load_weekly_sales_from_dwh(v_start_date, v_end_date);

    RAISE NOTICE '3. Финальная статистика...';
    SELECT * INTO v_stats FROM mart.get_mart_statistics();

    RAISE NOTICE 'Статистика витрины:';
    RAISE NOTICE '  - Всего записей: %', v_stats.total_records;
    RAISE NOTICE '  - Последнее обновление: %', v_stats.last_update;
    RAISE NOTICE '  - Период данных: с % по %', v_stats.min_week_start, v_stats.max_week_end;

    RAISE NOTICE '=== ОБНОВЛЕНИЕ ЗАВЕРШЕНО ===';
END;
$$;

-- Инициализация витрины данных
DO $$
DECLARE
    v_fact_sales_count BIGINT;
    v_dim_week_count BIGINT;
    v_stats RECORD;
    v_min_date TIMESTAMPTZ;
    v_max_date TIMESTAMPTZ;
    v_start_date DATE;
    v_end_date DATE;
BEGIN
    RAISE NOTICE '=== Начало инициализации витрины данных ===';

    SELECT COUNT(*) INTO v_fact_sales_count FROM dwh.fact_sales;

    IF v_fact_sales_count > 0 THEN
        RAISE NOTICE 'Найдено данных в DWH: % записей', v_fact_sales_count;

        RAISE NOTICE 'Заполняем календарь недель...';

        -- Получаем минимальную и максимальную даты продаж
        SELECT MIN(sale_date), MAX(sale_date)
        INTO v_min_date, v_max_date
        FROM dwh.fact_sales;

        IF v_min_date IS NOT NULL AND v_max_date IS NOT NULL THEN
            -- Вычисляем даты с расширением и явно приводим к DATE
            v_start_date := (v_min_date::DATE - INTERVAL '1 year')::DATE;
            v_end_date := (v_max_date::DATE + INTERVAL '1 year')::DATE;

            -- Вызываем процедуру с явно приведенными к DATE параметрами
            CALL mart.populate_week_calendar(v_start_date, v_end_date);

            -- Загружаем все доступные данные
            CALL mart.load_weekly_sales_from_dwh(
                v_min_date::DATE,
                v_max_date::DATE
            );
        END IF;

        SELECT * INTO v_stats FROM mart.get_mart_statistics();

        RAISE NOTICE 'Инициализация витрины завершена:';
        RAISE NOTICE '  - Недель в календаре: %', v_stats.total_weeks;
        RAISE NOTICE '  - Филиалов: %', v_stats.total_branches;
        RAISE NOTICE '  - Товаров: %', v_stats.total_products;
        RAISE NOTICE '  - Записей в фактах: %', v_stats.total_records;
        RAISE NOTICE '  - Период данных: с % по %', v_stats.min_week_start, v_stats.max_week_end;
        RAISE NOTICE '  - Последнее обновление: %', v_stats.last_update;
    ELSE
        RAISE NOTICE 'В DWH нет данных для загрузки в витрину';

        RAISE NOTICE 'Создаем пустой календарь недель...';
        CALL mart.populate_week_calendar(
            (CURRENT_DATE - INTERVAL '6 months')::DATE,
            (CURRENT_DATE + INTERVAL '6 months')::DATE
        );
    END IF;

    RAISE NOTICE 'Инициализация завершена';
END;
$$;