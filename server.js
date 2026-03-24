/**
 * LUXE E-Commerce Backend
 * Node.js + Express + PostgreSQL + Redis
 * Designed for AWS EC2 Auto Scaling Group deployment
 */

const express = require('express');
const cors = require('cors');
const helmet = require('helmet');
const compression = require('compression');
const rateLimit = require('express-rate-limit');
const { Pool } = require('pg');
const Redis = require('ioredis');
const { S3Client, PutObjectCommand } = require('@aws-sdk/client-s3');
const multer = require('multer');
const winston = require('winston');
require('dotenv').config();

const app = express();
const PORT = process.env.PORT || 3000;

// ── Logger ─────────────────────────────────────────────────
const logger = winston.createLogger({
  level: 'info',
  format: winston.format.combine(
    winston.format.timestamp(),
    winston.format.json()
  ),
  transports: [
    new winston.transports.Console(),
    new winston.transports.File({ filename: 'logs/app.log' }),
  ],
});

// ── Database (RDS PostgreSQL) ───────────────────────────────
const db = new Pool({
  connectionString: process.env.DATABASE_URL,
  max: 20,
  idleTimeoutMillis: 30000,
  connectionTimeoutMillis: 2000,
  ssl: { rejectUnauthorized: false },
});

db.on('error', (err) => logger.error('DB pool error', { err }));

// ── Redis (ElastiCache) ────────────────────────────────────
const redis = new Redis(process.env.REDIS_URL, {
  retryStrategy: (times) => Math.min(times * 50, 2000),
  lazyConnect: true,
});

redis.on('error', (err) => logger.warn('Redis error', { err }));

// ── S3 Client ──────────────────────────────────────────────
const s3 = new S3Client({ region: process.env.AWS_REGION });
const upload = multer({ storage: multer.memoryStorage(), limits: { fileSize: 10 * 1024 * 1024 } });

// ── Middleware ─────────────────────────────────────────────
app.use(helmet({
  contentSecurityPolicy: false,   // handled by CloudFront
  crossOriginResourcePolicy: { policy: 'cross-origin' },
}));
app.use(compression());
app.use(cors({ origin: process.env.ALLOWED_ORIGINS?.split(',') || '*', credentials: true }));
app.use(express.json({ limit: '10mb' }));
app.use(express.urlencoded({ extended: true }));

// Trust proxy — needed behind ALB
app.set('trust proxy', 1);

// Rate limiting — supplementary to WAF
const limiter = rateLimit({ windowMs: 15 * 60 * 1000, max: 300, standardHeaders: true });
app.use('/api', limiter);

// ── Request Logging ────────────────────────────────────────
app.use((req, res, next) => {
  const start = Date.now();
  res.on('finish', () => {
    logger.info('request', {
      method: req.method, path: req.path,
      status: res.statusCode, ms: Date.now() - start,
      ip: req.ip,
    });
  });
  next();
});

// ── Health Check (required by ALB) ─────────────────────────
app.get('/health', async (req, res) => {
  const checks = { status: 'ok', timestamp: new Date().toISOString() };
  try {
    await db.query('SELECT 1');
    checks.database = 'healthy';
  } catch { checks.database = 'unhealthy'; checks.status = 'degraded'; }
  try {
    await redis.ping();
    checks.cache = 'healthy';
  } catch { checks.cache = 'degraded'; }
  res.status(checks.status === 'ok' ? 200 : 503).json(checks);
});

// ── Cache Helper ───────────────────────────────────────────
async function cached(key, ttl, fn) {
  try {
    const hit = await redis.get(key);
    if (hit) return JSON.parse(hit);
  } catch {}
  const data = await fn();
  try { await redis.setex(key, ttl, JSON.stringify(data)); } catch {}
  return data;
}

// ── PRODUCTS API ───────────────────────────────────────────
app.get('/api/products', async (req, res) => {
  try {
    const { category, page = 1, limit = 20, sort = 'created_at', q } = req.query;
    const offset = (page - 1) * limit;
    const cacheKey = `products:${category}:${page}:${limit}:${sort}:${q}`;

    const data = await cached(cacheKey, 300, async () => {
      let query = `
        SELECT p.*, c.name AS category_name,
               AVG(r.rating)::numeric(3,1) AS avg_rating,
               COUNT(r.id) AS review_count
        FROM products p
        LEFT JOIN categories c ON c.id = p.category_id
        LEFT JOIN reviews r ON r.product_id = p.id
        WHERE p.active = TRUE
      `;
      const params = [];
      if (category) { params.push(category); query += ` AND c.slug = $${params.length}`; }
      if (q) { params.push(`%${q}%`); query += ` AND p.name ILIKE $${params.length}`; }
      query += ` GROUP BY p.id, c.name ORDER BY p.${sort} DESC LIMIT $${params.length + 1} OFFSET $${params.length + 2}`;
      params.push(limit, offset);
      const { rows } = await db.query(query, params);
      const { rows: [{ count }] } = await db.query('SELECT COUNT(*) FROM products WHERE active = TRUE');
      return { products: rows, total: parseInt(count), page: parseInt(page), limit: parseInt(limit) };
    });

    res.json(data);
  } catch (err) {
    logger.error('GET /api/products', { err });
    res.status(500).json({ error: 'Failed to fetch products' });
  }
});

app.get('/api/products/:id', async (req, res) => {
  try {
    const { rows } = await db.query(
      `SELECT p.*, c.name AS category_name,
              json_agg(pi.url ORDER BY pi.sort_order) AS images
       FROM products p
       LEFT JOIN categories c ON c.id = p.category_id
       LEFT JOIN product_images pi ON pi.product_id = p.id
       WHERE p.id = $1 AND p.active = TRUE
       GROUP BY p.id, c.name`,
      [req.params.id]
    );
    if (!rows.length) return res.status(404).json({ error: 'Product not found' });
    await redis.incr(`product:${req.params.id}:views`);
    res.json(rows[0]);
  } catch (err) {
    logger.error('GET /api/products/:id', { err });
    res.status(500).json({ error: 'Server error' });
  }
});

// ── CART API ───────────────────────────────────────────────
app.get('/api/cart/:sessionId', async (req, res) => {
  try {
    const cart = await redis.get(`cart:${req.params.sessionId}`);
    res.json(cart ? JSON.parse(cart) : { items: [], total: 0 });
  } catch {
    res.json({ items: [], total: 0 });
  }
});

app.post('/api/cart/:sessionId/items', async (req, res) => {
  try {
    const { productId, quantity = 1 } = req.body;
    const key = `cart:${req.params.sessionId}`;
    const cartRaw = await redis.get(key);
    const cart = cartRaw ? JSON.parse(cartRaw) : { items: [] };

    const existing = cart.items.find(i => i.productId === productId);
    if (existing) existing.quantity += quantity;
    else {
      const { rows } = await db.query('SELECT id, name, price FROM products WHERE id = $1', [productId]);
      if (!rows.length) return res.status(404).json({ error: 'Product not found' });
      cart.items.push({ productId, quantity, ...rows[0] });
    }

    cart.total = cart.items.reduce((s, i) => s + parseFloat(i.price) * i.quantity, 0);
    await redis.setex(key, 86400 * 7, JSON.stringify(cart));   // 7-day cart TTL
    res.json(cart);
  } catch (err) {
    logger.error('POST /api/cart', { err });
    res.status(500).json({ error: 'Cart update failed' });
  }
});

// ── ORDERS API ─────────────────────────────────────────────
app.post('/api/orders', async (req, res) => {
  const client = await db.connect();
  try {
    await client.query('BEGIN');
    const { sessionId, shippingAddress, paymentToken } = req.body;
    const cartRaw = await redis.get(`cart:${sessionId}`);
    if (!cartRaw) return res.status(400).json({ error: 'Cart not found' });
    const cart = JSON.parse(cartRaw);

    // Insert order
    const { rows: [order] } = await client.query(
      `INSERT INTO orders (status, total, shipping_address, session_id)
       VALUES ('pending', $1, $2, $3) RETURNING id`,
      [cart.total, JSON.stringify(shippingAddress), sessionId]
    );

    // Insert order items
    for (const item of cart.items) {
      await client.query(
        `INSERT INTO order_items (order_id, product_id, quantity, unit_price)
         VALUES ($1, $2, $3, $4)`,
        [order.id, item.productId, item.quantity, item.price]
      );
      // Decrement stock
      await client.query(
        `UPDATE products SET stock = stock - $1 WHERE id = $2 AND stock >= $1`,
        [item.quantity, item.productId]
      );
    }

    await client.query('COMMIT');
    await redis.del(`cart:${sessionId}`);
    logger.info('order created', { orderId: order.id, total: cart.total });
    res.status(201).json({ orderId: order.id, status: 'pending' });
  } catch (err) {
    await client.query('ROLLBACK');
    logger.error('POST /api/orders', { err });
    res.status(500).json({ error: 'Order creation failed' });
  } finally {
    client.release();
  }
});

// ── MEDIA UPLOAD ───────────────────────────────────────────
app.post('/api/media/upload', upload.single('file'), async (req, res) => {
  if (!req.file) return res.status(400).json({ error: 'No file provided' });
  try {
    const key = `media/${Date.now()}-${req.file.originalname.replace(/[^a-zA-Z0-9.-]/g, '_')}`;
    await s3.send(new PutObjectCommand({
      Bucket: process.env.S3_BUCKET,
      Key: key,
      Body: req.file.buffer,
      ContentType: req.file.mimetype,
      CacheControl: 'max-age=31536000',
    }));
    const url = `https://${process.env.CLOUDFRONT_DOMAIN}/${key}`;
    res.json({ url, key });
  } catch (err) {
    logger.error('media upload', { err });
    res.status(500).json({ error: 'Upload failed' });
  }
});

// ── CATEGORIES ─────────────────────────────────────────────
app.get('/api/categories', async (req, res) => {
  try {
    const data = await cached('categories:all', 3600, async () => {
      const { rows } = await db.query('SELECT * FROM categories ORDER BY name');
      return rows;
    });
    res.json(data);
  } catch (err) {
    res.status(500).json({ error: 'Server error' });
  }
});

// ── 404 ────────────────────────────────────────────────────
app.use((req, res) => res.status(404).json({ error: 'Not found' }));

// ── Error Handler ──────────────────────────────────────────
app.use((err, req, res, next) => {
  logger.error('unhandled error', { err, path: req.path });
  res.status(500).json({ error: 'Internal server error' });
});

// ── Graceful Shutdown ──────────────────────────────────────
const server = app.listen(PORT, () => {
  logger.info(`LUXE backend running on port ${PORT}`, { pid: process.pid });
});

process.on('SIGTERM', async () => {
  logger.info('SIGTERM received — shutting down gracefully');
  server.close(async () => {
    await db.end();
    await redis.quit();
    process.exit(0);
  });
  setTimeout(() => process.exit(1), 10000);
});

module.exports = app;
