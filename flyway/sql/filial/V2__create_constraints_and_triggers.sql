ALTER TABLE customer ADD CONSTRAINT customer_uid_uniq UNIQUE (customer_uid);
ALTER TABLE product ADD CONSTRAINT product_uid_uniq UNIQUE (product_uid);
ALTER TABLE category ADD CONSTRAINT category_uid_uniq UNIQUE (category_uid);
ALTER TABLE product_category ADD CONSTRAINT product_category_uid_uniq UNIQUE (uid_product_category);
ALTER TABLE sale ADD CONSTRAINT sale_uid_uniq UNIQUE (sale_uid);
ALTER TABLE sale_item ADD CONSTRAINT sale_item_uid_uniq UNIQUE (sale_item_uid);

ALTER TABLE product_category
  ADD CONSTRAINT fk_pc_product FOREIGN KEY (product_id) REFERENCES product(id) ON DELETE CASCADE;

ALTER TABLE product_category
  ADD CONSTRAINT fk_pc_category FOREIGN KEY (category_id) REFERENCES category(id) ON DELETE RESTRICT;

ALTER TABLE sale
  ADD CONSTRAINT fk_sale_customer FOREIGN KEY (customer_id) REFERENCES customer(id) ON DELETE RESTRICT;

ALTER TABLE sale_item
  ADD CONSTRAINT fk_si_sale FOREIGN KEY (sale_id) REFERENCES sale(id) ON DELETE CASCADE;

ALTER TABLE sale_item
  ADD CONSTRAINT fk_si_product FOREIGN KEY (product_id) REFERENCES product(id) ON DELETE RESTRICT;

CREATE INDEX IF NOT EXISTS idx_sale_customer_id ON sale(customer_id);
CREATE INDEX IF NOT EXISTS idx_si_sale_id ON sale_item(sale_id);
CREATE INDEX IF NOT EXISTS idx_si_product_id ON sale_item(product_id);
CREATE INDEX IF NOT EXISTS idx_pc_product_id ON product_category(product_id);
CREATE INDEX IF NOT EXISTS idx_pc_category_id ON product_category(category_id);

CREATE OR REPLACE FUNCTION set_modified_date()
RETURNS trigger AS $$
BEGIN
  NEW.modified_date := now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_customer_moddate ON customer;
CREATE TRIGGER trg_customer_moddate BEFORE INSERT OR UPDATE ON customer
  FOR EACH ROW EXECUTE FUNCTION set_modified_date();

DROP TRIGGER IF EXISTS trg_product_moddate ON product;
CREATE TRIGGER trg_product_moddate BEFORE INSERT OR UPDATE ON product
  FOR EACH ROW EXECUTE FUNCTION set_modified_date();

DROP TRIGGER IF EXISTS trg_category_moddate ON category;
CREATE TRIGGER trg_category_moddate BEFORE INSERT OR UPDATE ON category
  FOR EACH ROW EXECUTE FUNCTION set_modified_date();

DROP TRIGGER IF EXISTS trg_product_category_moddate ON product_category;
CREATE TRIGGER trg_product_category_moddate BEFORE INSERT OR UPDATE ON product_category
  FOR EACH ROW EXECUTE FUNCTION set_modified_date();

DROP TRIGGER IF EXISTS trg_sale_moddate ON sale;
CREATE TRIGGER trg_sale_moddate BEFORE INSERT OR UPDATE ON sale
  FOR EACH ROW EXECUTE FUNCTION set_modified_date();

DROP TRIGGER IF EXISTS trg_sale_item_moddate ON sale_item;
CREATE TRIGGER trg_sale_item_moddate BEFORE INSERT OR UPDATE ON sale_item
  FOR EACH ROW EXECUTE FUNCTION set_modified_date();


-- Скрипт для добавления тестовых данных в филиал east
-- Подключение: psql -h localhost -U postgres -d filial_east

-- 1. Добавление категорий
INSERT INTO category (category_name) VALUES
('Электроника'), ('Одежда'), ('Продукты'), ('Книги'), ('Спорт'),
('Мебель'), ('Косметика'), ('Автотовары'), ('Игрушки'), ('Обувь'),
('Аксессуары'), ('Инструменты'), ('Садовый инвентарь'), ('Канцтовары'), ('Бытовая техника'),
('Ювелирные изделия'), ('Часы'), ('Сумки'), ('Посуда'), ('Текстиль')
ON CONFLICT (category_name) DO NOTHING;

-- 2. Добавление клиентов
INSERT INTO customer (customer_name) VALUES
('Иванов Иван'), ('Петрова Мария'), ('Сидоров Петр'), ('Козлова Анна'), ('Смирнов Дмитрий'),
('Волкова Елена'), ('Новиков Алексей'), ('Федорова Ольга'), ('Морозов Сергей'), ('Павлова Наталья'),
('Соколов Андрей'), ('Лебедева Татьяна'), ('Кузнецов Игорь'), ('Новикова Ирина'), ('Попов Владимир'),
('Васильева Светлана'), ('Семенов Роман'), ('Михайлова Юлия'), ('Фролов Максим'), ('Андреева Екатерина')
ON CONFLICT DO NOTHING;

-- 3. Добавление продуктов
INSERT INTO product (sku, product_name, price) VALUES
('SKU001', 'Ноутбук', 50000.00), ('SKU002', 'Телефон', 30000.00), ('SKU003', 'Планшет', 25000.00),
('SKU004', 'Наушники', 5000.00), ('SKU005', 'Клавиатура', 2000.00), ('SKU006', 'Мышь', 1000.00),
('SKU007', 'Футболка', 1500.00), ('SKU008', 'Джинсы', 3000.00), ('SKU009', 'Кроссовки', 5000.00),
('SKU010', 'Рубашка', 2000.00), ('SKU011', 'Книга', 500.00), ('SKU012', 'Блокнот', 300.00),
('SKU013', 'Ручка', 50.00), ('SKU014', 'Хлеб', 100.00), ('SKU015', 'Молоко', 80.00),
('SKU016', 'Стол', 10000.00), ('SKU017', 'Стул', 2000.00), ('SKU018', 'Лампа', 1500.00),
('SKU019', 'Ковер', 5000.00), ('SKU020', 'Шторы', 3000.00)
ON CONFLICT (sku) DO NOTHING;

-- 4. Добавление связей продукт-категория
INSERT INTO product_category (product_id, category_id)
SELECT p.id, c.id
FROM product p, category c
WHERE (p.sku, c.category_name) IN (
    ('SKU001', 'Электроника'), ('SKU002', 'Электроника'), ('SKU003', 'Электроника'),
    ('SKU004', 'Электроника'), ('SKU005', 'Электроника'), ('SKU006', 'Электроника'),
    ('SKU007', 'Одежда'), ('SKU008', 'Одежда'), ('SKU009', 'Обувь'),
    ('SKU010', 'Одежда'), ('SKU011', 'Книги'), ('SKU012', 'Канцтовары'),
    ('SKU013', 'Канцтовары'), ('SKU014', 'Продукты'), ('SKU015', 'Продукты'),
    ('SKU016', 'Мебель'), ('SKU017', 'Мебель'), ('SKU018', 'Мебель'),
    ('SKU019', 'Текстиль'), ('SKU020', 'Текстиль')
)
ON CONFLICT (product_id, category_id) DO NOTHING;

-- 5. Добавление продаж
INSERT INTO sale (customer_id, sale_date, in_total)
SELECT
    c.id,
    NOW() - (random() * INTERVAL '30 days'),
    (random() * 50000 + 1000)::numeric(12,2)
FROM customer c
LIMIT 20
ON CONFLICT DO NOTHING;

-- 6. Добавление позиций продаж
INSERT INTO sale_item (sale_id, product_id, quantity, unit_price)
SELECT
    s.id,
    p.id,
    (random() * 5 + 1)::int,
    (random() * 1000 + 100)::numeric(12,2)
FROM sale s
CROSS JOIN LATERAL (
    SELECT id FROM product ORDER BY random() LIMIT (random() * 3 + 1)::int
) p
WHERE s.id IN (SELECT id FROM sale ORDER BY id LIMIT 20)
LIMIT 40
ON CONFLICT DO NOTHING;

-- 7. Обновление итоговых сумм продаж
UPDATE sale s
SET in_total = (
    SELECT COALESCE(SUM(si.line_total), 0)
    FROM sale_item si
    WHERE si.sale_id = s.id
)
WHERE EXISTS (SELECT 1 FROM sale_item si WHERE si.sale_id = s.id);
