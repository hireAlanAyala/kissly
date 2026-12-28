// Stands in for a bank, which knows how each charge went. Here the
// charge's name says it: `paid-1`, `declined-1`, and any other is still
// open. A real one is asked with `fetch`.
export const bank = {
  async get(charge: string): Promise<{ status: string }> {
    await new Promise((done) => setTimeout(done, 100));
    if (charge.startsWith("paid-")) return { status: "succeeded" };
    if (charge.startsWith("declined-")) return { status: "declined" };
    return { status: "pending" };
  },
};
