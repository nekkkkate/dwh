TRUNCATE TABLE dwh.fact_sales CASCADE;
TRUNCATE TABLE dwh.dim_sale CASCADE;
TRUNCATE TABLE dwh.dim_product_category CASCADE;
TRUNCATE TABLE dwh.dim_product CASCADE;
TRUNCATE TABLE dwh.dim_category CASCADE;
TRUNCATE TABLE dwh.dim_customer CASCADE;

-- Сброс последовательностей после очистки таблиц
ALTER SEQUENCE IF EXISTS dwh.dim_customer_customer_key_seq RESTART WITH 1;
ALTER SEQUENCE IF EXISTS dwh.dim_category_category_key_seq RESTART WITH 1;
ALTER SEQUENCE IF EXISTS dwh.dim_product_product_key_seq RESTART WITH 1;
ALTER SEQUENCE IF EXISTS dwh.dim_product_category_product_category_key_seq RESTART WITH 1;
ALTER SEQUENCE IF EXISTS dwh.dim_sale_sale_key_seq RESTART WITH 1;
ALTER SEQUENCE IF EXISTS dwh.fact_sales_sale_item_key_seq RESTART WITH 1;

-- dim_branch — справочник -> не очищаем
