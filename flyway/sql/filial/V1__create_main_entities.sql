CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- Создание последовательностей для первичных ключей
CREATE SEQUENCE IF NOT EXISTS customer_id_seq;
CREATE SEQUENCE IF NOT EXISTS product_id_seq;
CREATE SEQUENCE IF NOT EXISTS category_id_seq;
CREATE SEQUENCE IF NOT EXISTS product_category_id_seq;
CREATE SEQUENCE IF NOT EXISTS sale_id_seq;
CREATE SEQUENCE IF NOT EXISTS sale_item_id_seq;

CREATE TABLE IF NOT EXISTS customer (
  id int PRIMARY KEY DEFAULT nextval('customer_id_seq'),
  customer_name VARCHAR(50) NOT NULL,
  customer_uid uuid NOT NULL DEFAULT gen_random_uuid(),
  modified_date timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS product (
  id int PRIMARY KEY DEFAULT nextval('product_id_seq'),
  sku text UNIQUE NOT NULL,
  product_name VARCHAR(50) NOT NULL,
  price numeric(12,2) NOT NULL CHECK (price >= 0),
  product_uid uuid NOT NULL DEFAULT gen_random_uuid(),
  modified_date timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS category (
  id int PRIMARY KEY DEFAULT nextval('category_id_seq'),
  category_name VARCHAR(50) UNIQUE NOT NULL,
  category_uid uuid NOT NULL DEFAULT gen_random_uuid(),
  modified_date timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS product_category (
  id int PRIMARY KEY DEFAULT nextval('product_category_id_seq'),
  product_id int NOT NULL,
  category_id int NOT NULL,
  uid_product_category uuid NOT NULL DEFAULT gen_random_uuid(),
  modified_date timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT product_category_uniq UNIQUE (product_id, category_id)
);

CREATE TABLE IF NOT EXISTS sale (
  id int PRIMARY KEY DEFAULT nextval('sale_id_seq'),
  customer_id int NOT NULL,
  sale_date timestamptz NOT NULL DEFAULT now(),
  in_total numeric(12,2) NOT NULL DEFAULT 0,
  sale_uid uuid NOT NULL DEFAULT gen_random_uuid(),
  modified_date timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS sale_item (
  id int PRIMARY KEY DEFAULT nextval('sale_item_id_seq'),
  sale_id int NOT NULL,
  product_id int NOT NULL,
  quantity int NOT NULL CHECK (quantity > 0),
  unit_price numeric(12,2) NOT NULL CHECK (unit_price >= 0),
  line_total numeric(14,2) GENERATED ALWAYS AS (quantity * unit_price) STORED,
  sale_item_uid uuid NOT NULL DEFAULT gen_random_uuid(),
  modified_date timestamptz NOT NULL DEFAULT now()
);