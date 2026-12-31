-- When an order's charge was asked for (schema.sql, `orders`), so that
-- mark_lost_charges.ts finds one whose worker was lost.
--
-- An order there that is `charging` counts as asked for long ago, and is
-- marked `unknown` in the first minute. No worker of it runs: a server
-- applies this as it starts, and a start ends every worker of before.

ALTER TABLE orders ADD COLUMN charge_asked_at_ms INTEGER NOT NULL DEFAULT 0;

CREATE INDEX order_charging ON orders (charge_asked_at_ms) WHERE payment_status = 'charging';
