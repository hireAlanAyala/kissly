// What the shop takes of what a person types, at most, and what it says to
// one who typed something else. A person is told what is wrong, so `route`
// does not judge it: it returns null, which says nothing, only for a request
// no page of the shop sends. `handle` judges, before it writes, and answers
// "invalid"; `render` calls the same function for the messages. Nothing over
// a limit is written. The schema does not state them: a product made before
// them may break one, and stays as it is until it is edited.

import { price } from "./money.js";

// The name of a product or a collection, in characters. The home page
// shows fifty of each and is live, so it holds 65,009 bytes: a hundred
// names of a hundred characters are 30,000 bytes at most (a character is
// at most three), and leave room for all the rest of the page.
export const name_length_max = 100;

// A price: a million dollars. Far above what the shop sells, and low
// enough to catch a price typed with digits too many.
export const price_cents_max = 100_000_000;

// What a product's stock may be set to. Stock moves by adding to it (a
// transfer, a cancelled order given back), and must stay a number
// JavaScript holds exactly, below 2^53: that is nine million times this.
export const inventory_max = 1_000_000_000;

// An email address, in characters: the longest that mail can be sent to
// (RFC 5321).
export const email_length_max = 254;

// The address of an image, in bytes of JSON: how a worker is given it
// and gives it back, beside the thumbnail's own (process_image.ts), in
// at most 4,096. Real ones, signed ones too, are under 2,000.
export const image_url_json_max = 3_000;

// The most products one order holds. A handle makes at most 21 writes,
// and an order makes two per product (its inventory, its line) and one
// more (the order): 10 × 2 + 1. A query that gives back an order's stock
// asks for one more, 11, so that a line past the limit fails the action
// and is not left out in silence.
export const order_products_max = 10;

// What no text of a page may hold: the control characters, other than
// tab and line breaks. Text pasted from a document can carry one, and a
// render that writes one fails: a name with one would take the home page
// down for everyone.
export const control_characters = /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/;

// Each function below says what is wrong with some of what was typed: a
// message for every field, "" for one that is fine. Every field is always
// there, so an answer that sets them all takes back the last one's.

export function any_problem(problems: Record<string, string>): boolean {
  return Object.values(problems).some((message) => message !== "");
}

export function name_problem(name: unknown): string {
  if (typeof name !== "string" || name.trim() === "") return "Give it a name.";
  if (name.length > name_length_max) return `A name is at most ${name_length_max} characters.`;
  if (control_characters.test(name)) return "The name holds a character that cannot be shown.";
  return "";
}

// An email address; none at all is the caller's to judge.
export function email_problem(email: string): string {
  if (email.length > email_length_max) return `An email address is at most ${email_length_max} characters.`;
  if (control_characters.test(email)) return "The email address holds a character that cannot be shown.";
  return "";
}

// A product's, new (create_product.ts) or edited (update_product.ts).
export function product_problems(product: any) {
  const problems = { name_error: name_problem(product.name), description_error: "", price_error: "", inventory_error: "" };
  if (control_characters.test(product.description)) {
    problems.description_error = "The description holds a character that cannot be shown.";
  }
  // The schema refuses a price or a stock below zero too
  // (`product_price_not_negative`), as the backstop.
  if (!Number.isSafeInteger(product.price_cents) || product.price_cents < 0) {
    problems.price_error = "A price is a whole number of cents.";
  } else if (product.price_cents > price_cents_max) {
    problems.price_error = `A price is at most ${price(price_cents_max)}.`;
  }
  if (!Number.isSafeInteger(product.inventory) || product.inventory < 0) {
    problems.inventory_error = "Stock is a whole number, 0 or more.";
  } else if (product.inventory > inventory_max) {
    problems.inventory_error = `Stock is at most ${inventory_max}.`;
  }
  return problems;
}
