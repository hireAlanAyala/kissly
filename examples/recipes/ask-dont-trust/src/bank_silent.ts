// [prefetch] .bank_silent
export function prefetch() {
  return {};
}

// [handle] .bank_silent
export function handle() {
  return "ok"; // the order is still charging, so the cron asks again
}
