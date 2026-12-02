-- LIVE-03: the Friends and Activity tabs hear changes without a pull to refresh.
--
-- Friends shows friend requests and friendships (`friends`) and IOUs (`ious`, published by 061).
-- Activity lists `notifications`. Neither table was in the realtime publication, so a friend
-- request accepted on another phone, or a notification written by an Edge Function, appeared only
-- after the person pulled to refresh or reopened the app.
--
-- `friends` gets REPLICA IDENTITY FULL for the same reason 061 gave it to the balance tables:
-- declining a request or unfriending is a hard DELETE, and Supabase can only filter a DELETE by a
-- non-key column (requester_id, addressee_id) when the old row is logged in full.
--
-- `notifications` does not. The event that matters is the INSERT an Edge Function makes; the only
-- deletes are the recipient's own, made on the phone that is already showing the change.
--
-- What a subscriber can learn: INSERT/UPDATE events pass through each table's SELECT policy
-- (friends: either party; notifications: the recipient), so they reach only people who could
-- already read the row. DELETE events skip RLS and carry only the primary key: an opaque UUID.
-- Same accepted exposure as 061.
--
-- Idempotent, matching 037 and 061.

do $$
declare
  t text;
begin
  foreach t in array array['friends', 'notifications'] loop
    if not exists (
      select 1
      from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = t
    ) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
  execute 'alter table public.friends replica identity full';
end $$;
