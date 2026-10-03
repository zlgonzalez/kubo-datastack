-- ==============================================================================
-- examples/ecommerce/seed.sql: Sample Transactional Mutations for Testing
-- ==============================================================================

-- 1. Insert Customers
INSERT INTO public.customers (customer_id, name, email, status)
VALUES
    ('cust-101', 'Alice Johnson', 'alice@example.com', 'active'),
    ('cust-102', 'Bob Smith', 'bob@example.com', 'active'),
    ('cust-103', 'Charlie Brown', 'charlie@example.com', 'active'),
    ('cust-104', 'Diana Prince', 'diana@example.com', 'active'),
    ('cust-105', 'Evan Wright', 'evan@example.com', 'active')
ON CONFLICT (customer_id) DO UPDATE SET updated_at = NOW();

-- 2. Insert Orders
INSERT INTO public.orders (order_id, customer_id, amount, currency, status, order_date)
VALUES
    ('ord-001', 'cust-101', 150.00, 'USD', 'completed', '2026-10-01'),
    ('ord-002', 'cust-101', 89.50,  'USD', 'pending',   '2026-10-01'),
    ('ord-003', 'cust-102', 299.99, 'USD', 'completed', '2026-10-01'),
    ('ord-004', 'cust-102', 45.00,  'USD', 'pending',   '2026-10-02'),
    ('ord-005', 'cust-103', 1250.00,'USD', 'pending',   '2026-10-02'),
    ('ord-006', 'cust-104', 320.10, 'USD', 'completed', '2026-10-02'),
    ('ord-007', 'cust-105', 75.25,  'USD', 'pending',   '2026-10-02'),
    ('ord-008', 'cust-103', 510.00, 'USD', 'pending',   '2026-10-02'),
    ('ord-009', 'cust-104', 99.00,  'USD', 'cancelled', '2026-10-02'),
    ('ord-010', 'cust-105', 18.50,  'USD', 'completed', '2026-10-02')
ON CONFLICT (order_id) DO UPDATE 
    SET amount = EXCLUDED.amount, status = EXCLUDED.status, updated_at = NOW();

-- 3. Insert Order Items
INSERT INTO public.order_items (item_id, order_id, product_name, quantity, unit_price)
VALUES
    ('item-001', 'ord-001', 'Wireless Headphones', 1, 150.00),
    ('item-002', 'ord-002', 'USB-C Cable', 2, 44.75),
    ('item-003', 'ord-003', 'Mechanical Keyboard', 1, 299.99),
    ('item-004', 'ord-004', 'Laptop Stand', 1, 45.00),
    ('item-005', 'ord-005', 'UltraWide Monitor', 1, 1250.00),
    ('item-006', 'ord-006', 'Office Chair', 1, 320.10),
    ('item-007', 'ord-007', 'Mousepad', 3, 25.08),
    ('item-008', 'ord-008', 'Desk Lamp', 2, 255.00),
    ('item-009', 'ord-009', 'Webcam', 1, 99.00),
    ('item-010', 'ord-010', 'Coffee Mug', 1, 18.50)
ON CONFLICT (item_id) DO UPDATE 
    SET quantity = EXCLUDED.quantity, unit_price = EXCLUDED.unit_price;

-- 4. Simulate Transactional Updates
UPDATE public.orders
SET status = 'completed', amount = 95.00, updated_at = NOW()
WHERE order_id = 'ord-002';

UPDATE public.orders
SET status = 'shipped', updated_at = NOW()
WHERE order_id = 'ord-004';

-- 5. Simulate Transactional Deletions (CDC delete test)
DELETE FROM public.orders
WHERE order_id = 'ord-009';
