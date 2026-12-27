import type { RenderContext, Page } from "tigerweb-node";

// An action's answer: signals of the page whose script called it, which
// keeps the page, and what was typed in it, as it is; markup for any other
// request (`ctx.dispatch` null: curl, a form without the script), which
// cannot carry a signal.
export function answer(
  ctx: RenderContext, page: Page, signals: Record<string, string>, markup: string,
): void {
  if (ctx.dispatch === null) {
    page.html(markup, {});
    return;
  }
  page.sig(signals);
}

// What is wrong with what was typed (limits.ts), as markup. Only the
// messages: what was typed is not written back.
export function problem_list(problems: Record<string, string>): string {
  const messages = Object.values(problems).filter((message) => message !== "");
  return messages.map((message) => `<div class="error">${message}</div>`).join("");
}

// A refusal in one sentence: the page's `message`. With `problems`, so
// that what an earlier answer said beside a field does not stay there.
export function refuse(
  ctx: RenderContext, page: Page, problems: Record<string, string>, message: string,
): void {
  answer(ctx, page, { ...problems, message }, `<div class="error">${message}</div>`);
}
