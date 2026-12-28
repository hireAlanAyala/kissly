// Stands in for the card company, whose answer is one of three words.
// Here the card's name says it. A real one is asked with `fetch`.
export const card = {
  async charge(name: string): Promise<{ status: string }> {
    await new Promise((done) => setTimeout(done, 100));
    if (name.startsWith("good")) return { status: "succeeded" };
    if (name.startsWith("bad")) return { status: "declined" };
    return { status: "pending" };
  },
};
