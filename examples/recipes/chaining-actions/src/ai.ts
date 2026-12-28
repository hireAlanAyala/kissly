// Stands in for an AI service: it takes three seconds, and gives the
// first sentence back. A real one is called with `fetch`.
export const ai = {
  async summarize(text: string): Promise<string> {
    await new Promise((done) => setTimeout(done, 3000));
    return "In short: " + text.split(".")[0] + ".";
  },
};
