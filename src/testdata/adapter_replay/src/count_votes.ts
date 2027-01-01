import type { WorkerContext, ReadDb } from "kissly";
import { action } from "kissly";

// Counts an item's votes. An item nobody voted for fails the run, so
// that its failed action is recorded too (count_failed.ts).

// [worker] .count_votes
// timeout 30s
// failed .count_failed
export async function count_votes(ctx: WorkerContext<{ name: string }>, db: ReadDb) {
  const counted = await db.query("SELECT COUNT(*) AS votes FROM votes WHERE item_id = ?1", [ctx.id]);
  if (counted.votes === 0) throw new Error(`nobody voted for ${ctx.data.name}`);
  action.votes_counted(ctx.id, { votes: counted.votes });
}
