// Stands in for the card company. A real one is asked with `fetch`, and
// answers a key it has seen before with what it did then.
export const card = {
  async charge(_key: string): Promise<void> {
    await new Promise((done) => setTimeout(done, 100));
  },
};
