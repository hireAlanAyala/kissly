// Stands in for the card company. A real one is asked with `fetch`.
export const card = {
  async charge(amount: number): Promise<{ taken: number }> {
    await new Promise((done) => setTimeout(done, 100));
    return { taken: amount };
  },
};
