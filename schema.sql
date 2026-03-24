-- =============================================================
-- LUXE E-Commerce — PostgreSQL Schema
-- Amazon RDS PostgreSQL 15
-- =============================================================

CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ── Users ─────────────────────────────────────────────────
CREATE TABLE users (
    id          UUID DEFAULT uuid_generate_v4() PRIMARY KEY,
    email       VARCHAR(255) UNIQUE NOT NULL,
    password    TEXT NOT NULL,
    first_name  VARCHAR(100),
    last_name   VARCHAR(100),
    role        VARCHAR(20) DEFAULT 'customer' CHECK (role IN ('customer','admin')),
    created_at  TIMESTAMPTZ DEFAULT NOW(),
    updated_at  TIMESTAMPTZ DEFAULT NOW()
);

-- ── Categories ────────────────────────────────────────────
CREATE TABLE categories (
    id          SERIAL PRIMARY KEY,
    name        VARCHAR(100) NOT NULL,
    slug        VARCHAR(100) UNIQUE NOT NULL,
    description TEXT,
    created_at  TIMESTAMPTZ DEFAULT NOW()
);

-- ── Products ──────────────────────────────────────────────
CREATE TABLE products (
    id          UUID DEFAULT uuid_generate_v4() PRIMARY KEY,
    name        VARCHAR(255) NOT NULL,
    description TEXT,
    price       NUMERIC(10,2) NOT NULL CHECK (price >= 0),
    compare_price NUMERIC(10,2),
    stock       INTEGER NOT NULL DEFAULT 0 CHECK (stock >= 0),
    sku         VARCHAR(100) UNIQUE,
    category_id INTEGER REFERENCES categories(id),
    brand       VARCHAR(100),
    tags        TEXT[],
    active      BOOLEAN DEFAULT TRUE,
    created_at  TIMESTAMPTZ DEFAULT NOW(),
    updated_at  TIMESTAMPTZ DEFAULT NOW()
);

CREATE INDEX idx_products_category ON products(category_id);
CREATE INDEX idx_products_active    ON products(active);
CREATE INDEX idx_products_name      ON products USING gin(to_tsvector('english', name));

-- ── Product Images ────────────────────────────────────────
CREATE TABLE product_images (
    id          SERIAL PRIMARY KEY,
    product_id  UUID REFERENCES products(id) ON DELETE CASCADE,
    url         TEXT NOT NULL,
    alt         VARCHAR(255),
    sort_order  INTEGER DEFAULT 0
);

-- ── Orders ────────────────────────────────────────────────
CREATE TABLE orders (
    id               UUID DEFAULT uuid_generate_v4() PRIMARY KEY,
    user_id          UUID REFERENCES users(id),
    session_id       VARCHAR(255),           -- for guest checkout
    status           VARCHAR(30) DEFAULT 'pending'
                     CHECK (status IN ('pending','paid','processing','shipped','delivered','cancelled','refunded')),
    total            NUMERIC(10,2) NOT NULL,
    shipping_address JSONB,
    payment_intent   VARCHAR(255),
    notes            TEXT,
    created_at       TIMESTAMPTZ DEFAULT NOW(),
    updated_at       TIMESTAMPTZ DEFAULT NOW()
);

CREATE INDEX idx_orders_user_id    ON orders(user_id);
CREATE INDEX idx_orders_status     ON orders(status);
CREATE INDEX idx_orders_created_at ON orders(created_at DESC);

-- ── Order Items ───────────────────────────────────────────
CREATE TABLE order_items (
    id          SERIAL PRIMARY KEY,
    order_id    UUID REFERENCES orders(id) ON DELETE CASCADE,
    product_id  UUID REFERENCES products(id),
    quantity    INTEGER NOT NULL CHECK (quantity > 0),
    unit_price  NUMERIC(10,2) NOT NULL
);

-- ── Reviews ───────────────────────────────────────────────
CREATE TABLE reviews (
    id          SERIAL PRIMARY KEY,
    product_id  UUID REFERENCES products(id) ON DELETE CASCADE,
    user_id     UUID REFERENCES users(id),
    rating      SMALLINT NOT NULL CHECK (rating BETWEEN 1 AND 5),
    title       VARCHAR(255),
    body        TEXT,
    verified    BOOLEAN DEFAULT FALSE,
    created_at  TIMESTAMPTZ DEFAULT NOW()
);

-- ── Addresses ─────────────────────────────────────────────
CREATE TABLE addresses (
    id          SERIAL PRIMARY KEY,
    user_id     UUID REFERENCES users(id) ON DELETE CASCADE,
    label       VARCHAR(50) DEFAULT 'Home',
    line1       VARCHAR(255) NOT NULL,
    line2       VARCHAR(255),
    city        VARCHAR(100) NOT NULL,
    state       VARCHAR(100),
    postal_code VARCHAR(20) NOT NULL,
    country     VARCHAR(100) DEFAULT 'US',
    is_default  BOOLEAN DEFAULT FALSE
);

-- ── Updated_at trigger ────────────────────────────────────
CREATE OR REPLACE FUNCTION update_updated_at()
RETURNS TRIGGER AS $$
BEGIN NEW.updated_at = NOW(); RETURN NEW; END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_users_updated    BEFORE UPDATE ON users    FOR EACH ROW EXECUTE FUNCTION update_updated_at();
CREATE TRIGGER trg_products_updated BEFORE UPDATE ON products FOR EACH ROW EXECUTE FUNCTION update_updated_at();
CREATE TRIGGER trg_orders_updated   BEFORE UPDATE ON orders   FOR EACH ROW EXECUTE FUNCTION update_updated_at();

-- ── Seed Data ─────────────────────────────────────────────
INSERT INTO categories (name, slug, description) VALUES
('Outerwear',   'outerwear',   'Coats, jackets, and wraps'),
('Accessories', 'accessories', 'Scarves, bags, gloves, and more'),
('Footwear',    'footwear',    'Boots, heels, and loafers'),
('Knitwear',    'knitwear',    'Sweaters, cardigans, and wraps'),
('Jewellery',   'jewellery',   'Fine jewellery and accessories');

INSERT INTO products (name, description, price, compare_price, stock, sku, category_id, brand, tags, active)
SELECT
  p.name, p.description, p.price, p.compare_price, p.stock, p.sku,
  c.id, p.brand, p.tags, TRUE
FROM (VALUES
  ('Merino Wool Coat',   'Double-faced merino, fully lined, structured lapel.',  485.00, 620.00, 24, 'OW-001', 'Outerwear',  'Atelier Studio', ARRAY['new','featured']),
  ('Silk Blend Scarf',   'Italian silk blend with hand-rolled edges.',            128.00, NULL,   50, 'AC-001', 'Accessories','Maison Verre',   ARRAY['bestseller']),
  ('Leather Tote',       'Full-grain leather, cotton canvas lining.',             295.00, 380.00, 18, 'AC-002', 'Accessories','Craft & Co.',    ARRAY['sale']),
  ('Cashmere Sweater',   'Grade-A Mongolian cashmere, relaxed fit.',              340.00, NULL,   30, 'KW-001', 'Knitwear',   'Nordic Knit',    ARRAY['limited']),
  ('Chelsea Boots',      'Calfskin leather, elasticated side panels.',            210.00, 260.00, 22, 'FW-001', 'Footwear',   'The Cobbler',    ARRAY['new','sale']),
  ('Linen Blazer',       'Unstructured Italian linen, patch pockets.',            395.00, NULL,   15, 'OW-002', 'Outerwear',  'Atelier Studio', ARRAY['trending']),
  ('Suede Gloves',       'Nappa suede, cashmere lining, touchscreen tips.',        88.00, 110.00, 40, 'AC-003', 'Accessories','Maison Verre',   ARRAY['sale']),
  ('Gold Cufflinks',     '18K gold-plated brass, engraved logo.',                 145.00, NULL,   60, 'JW-001', 'Jewellery',  'Craft & Co.',    ARRAY['new'])
) AS p(name, description, price, compare_price, stock, sku, cat_name, brand, tags)
JOIN categories c ON c.slug = LOWER(p.cat_name);
