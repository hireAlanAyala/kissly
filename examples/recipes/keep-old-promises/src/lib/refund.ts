import { dollars } from "./dollars.js";

type Booking = { starts_at: number; paid_cents: number; terms: number };

const HOUR = 60 * 60 * 1000;

export const TERMS_TODAY = 2;

function late(booking: Booking) {
  const half = Math.floor(booking.paid_cents / 2);
  switch (booking.terms) {
    case 1: return { hours: 24, back: half }; // January
    case 2: return { hours: 72, back: 0 }; // February
    default: throw new Error(`no terms ${booking.terms}`);
  }
}

export function refund(booking: Booking, now: number) {
  const { hours, back } = late(booking);
  const left = booking.starts_at - now;
  return left < hours * HOUR ? back : booking.paid_cents;
}

export function promise(booking: Booking) {
  const { hours, back } = late(booking);
  return `Cancel in the last ${hours} hours and you get ${dollars(back)} back.`;
}
