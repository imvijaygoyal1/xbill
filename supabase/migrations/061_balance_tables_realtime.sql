-- LIVE-01: Home hears about other members' changes.
--
-- Home's balances are computed from expenses, settlements and IOUs, and Home's realtime channel
-- watched only groups and group_members (037). A change another member made therefore reached
-- nobody until they pulled to refresh or relaunched. Worse, it left Home holding a stale copy of
-- the expense, which is how EDIT-03's false "changed by someone else" began.
--
-- REPLICA IDENTITY FULL is required for the DELETE events, not optional:
--   * all three tables are hard-deleted (no soft-delete column);
--   * Supabase can only filter a DELETE event by a non-key column (group_id, lender_id,
--     borrower_id) when the old row is logged in full. Without it a filtered subscription never
--     receives a delete, and an expense removed by someone else stays on everyone's Home.
--
-- What a subscriber can learn, stated plainly:
--   * INSERT/UPDATE events pass through each table's SELECT policy for the subscriber, so they
--     reach only people who could already read the row.
--   * Supabase does not apply RLS to DELETE events. With RLS enabled and FULL identity it sends
--     only the primary key. A client that names some group's id in its filter would therefore
--     learn "an expense with id X was deleted" for that group: an opaque UUID, for a group whose
--     own unguessable id it had to know already. Accepted.
--
-- Cost: FULL identity logs the whole old row on UPDATE/DELETE. These tables are small and
-- written at human speed. Idempotent, matching 037, so a re-run is a no-op.

do $$
declare
  t text;
begin
  foreach t in array array['expenses', 'settlements', 'ious'] loop
    if not exists (
      select 1
      from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = t
    ) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
    execute format('alter table public.%I replica identity full', t);
  end loop;
end $$;
