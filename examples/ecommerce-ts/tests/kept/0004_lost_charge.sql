-- An order whose charge was lost when the machine lost its power: it is
-- `charging`, and no worker runs for it. No test can come to it by requests,
-- as a worker in a test always ends. The rows are those `kissly check --keep`
-- wrote for Ann's order of two lamps, asked for at midnight of 1 January 2026,
-- with one word changed by hand: `payment_status` was `unknown`.
INSERT INTO order_items (rowid, order_id, product_id, name, quantity, price_cents, line_total_cents) VALUES (1, '58c769caa2808e1a2aaa0da395a41b91', 'f59ff0c66af7b3f50d6e060720615701', 'Lamp', 2, 1999, 3998);
INSERT INTO orders (rowid, id, total_cents, items_len, status, timeout_at, payment_ref, payment_status, charge_key, charge_id, email_status, visitor, user_id, charge_asked_at_ms) VALUES (1, '58c769caa2808e1a2aaa0da395a41b91', 3998, 1, 'pending', 0, '', 'charging', '58c769caa2808e1a2aaa0da395a41b91', '', '', '61da6f3dc380d50753175d61490b23df', '459519fb57759a61892ebf82e4f0e771', 1767225600000);
INSERT INTO products (rowid, id, name, description, price_cents, inventory, version, active, weight_grams, image_status, thumbnail_url, image_url) VALUES (1, 'f59ff0c66af7b3f50d6e060720615701', 'Lamp', '', 1999, 3, 2, 1, 0, '', '', '');
INSERT INTO users (rowid, user_id, email) VALUES (1, '459519fb57759a61892ebf82e4f0e771', 'ann@example.com');
