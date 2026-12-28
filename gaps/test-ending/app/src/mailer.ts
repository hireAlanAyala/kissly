// Stands in for the mail company. A real one is asked with `fetch`.
export const mailer = {
  async send(_about: string): Promise<void> {
    await new Promise((done) => setTimeout(done, 100));
  },
};
