// Stands in for the card company. A real one is asked with `fetch`.
export const card = {
  async refund(amount: number): Promise<{ back: number }> {
    await new Promise((done) => setTimeout(done, 100));
    return { back: amount };
  },
};
