-- slow-queries-l2-lab: schema + synthetic data (~500k customers, ~2M orders)
-- All data is synthetic. Run as the postgres superuser against database orders_lab.
\set ON_ERROR_STOP on
SET client_min_messages = warning;

DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS customers;

CREATE TABLE customers (
    id          bigint PRIMARY KEY,
    name        text        NOT NULL,
    email       text        NOT NULL,
    city        text        NOT NULL,
    created_at  timestamptz NOT NULL
);

CREATE TABLE orders (
    id           bigint PRIMARY KEY,
    customer_id  bigint        NOT NULL REFERENCES customers(id),
    status       text          NOT NULL,
    total        numeric(10,2) NOT NULL,
    created_at   timestamptz   NOT NULL
);

-- Emails are stored with mixed case on purpose (legacy imports did that).
INSERT INTO customers (id, name, email, city, created_at)
SELECT g,
       'Customer ' || g,
       CASE WHEN g % 3 = 0 THEN 'User' || g || '@Example.com'
            ELSE 'user' || g || '@example.com' END,
       (ARRAY['Guadalajara','Monterrey','CDMX','Puebla','Queretaro','Merida'])[1 + g % 6],
       now() - (g % 1500) * interval '1 day'
FROM generate_series(1, 500000) g;

-- Orders spread over the last 2 years, ~4 per customer.
INSERT INTO orders (id, customer_id, status, total, created_at)
SELECT g,
       1 + (hashint4(g)::bigint & 2147483647) % 500000,
       (ARRAY['NEW','PAID','SHIPPED','DELIVERED','CANCELLED'])[1 + g % 5],
       round((5 + (hashint4(g * 7)::bigint & 2147483647) % 500000 / 100.0)::numeric, 2),
       now() - ((hashint4(g * 13)::bigint & 2147483647) % (730 * 24 * 3600)) * interval '1 second'
FROM generate_series(1, 2000000) g;

-- Healthy baseline indexes (the incidents drop or replace some of them).
CREATE INDEX idx_orders_customer_id       ON orders (customer_id);
CREATE INDEX idx_orders_created_at        ON orders (created_at);
CREATE INDEX idx_customers_lower_email    ON customers (lower(email));

ANALYZE customers;
ANALYZE orders;
