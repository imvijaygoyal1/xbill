-- DUP-01: retrying "Save" after a lost response must not create a second expense.
--
-- The client cannot tell "the server never got it" from "the server saved it and the reply was
-- lost". Both surface as a network error, the person taps Save again, and before this migration
-- the second call inserted a second, identical expense: money counted twice for everyone.
--
-- The fix is an idempotency key the client already has a natural place for: the expense's own
-- primary key. The add sheet generates one UUID when it opens and sends it as `p_id` on every
-- attempt. The first call inserts with that id; any later call with the same id returns the
-- existing row instead of inserting.
--
-- Rules for a replay (p_id already exists):
--   * it is returned only to the person who recorded it (created_by = auth.uid()) and only for the
--     same group. Anyone else gets the ordinary unique-violation, so a guessed id reveals nothing
--     and can never return someone else's row.
--   * the stored row wins. A replay does not overwrite it with the second payload; the payloads are
--     identical by construction (one sheet, one draft id), and if they ever were not, silently
--     rewriting a saved expense is worse than returning what was saved.
--   * two concurrent calls with one id: the loser hits the primary key, the handler re-reads and
--     returns the winner's row.
--
-- Compatibility. `p_id uuid DEFAULT NULL`, appended last:
--   * clients 1.0-1.8 send 12 or 13 keys, never p_id, and resolve to this function with p_id NULL,
--     which takes exactly the old path (server-generated id). Nothing changes for them.
--   * adding a parameter changes the signature, and CREATE OR REPLACE would leave the old
--     13-argument function beside the new one. PostgREST would then find two candidates for an old
--     client's key set (H-11, migration 054). So the old one is DROPPED in the same transaction.
--   * every one of the eight existing DEFAULTs is reproduced verbatim (SPLIT-04 / 42P13, see 055).
--
-- Everything else is migration 055's body, unchanged: the SECDEF-03 sign-in guard, both
-- membership checks, created_by stamped from auth.uid(), the split-sum check.

drop function if exists public.add_expense_with_splits(
    uuid, uuid, numeric, text, text, text, text, text, public.split_input[],
    numeric, text, text, timestamptz);

create function public.add_expense_with_splits(
    p_group_id uuid,
    p_paid_by uuid,
    p_amount numeric,
    p_title text,
    p_category text,
    p_currency text DEFAULT 'USD'::text,
    p_notes text DEFAULT NULL::text,
    p_receipt_url text DEFAULT NULL::text,
    p_splits public.split_input[] DEFAULT ARRAY[]::public.split_input[],
    p_original_amount numeric DEFAULT NULL::numeric,
    p_original_currency text DEFAULT NULL::text,
    p_recurrence text DEFAULT 'none'::text,
    p_next_occurrence_date timestamptz DEFAULT NULL::timestamptz,
    p_id uuid DEFAULT NULL::uuid
) returns public.expenses
language plpgsql security definer set search_path = public as $$
DECLARE
    v_caller     uuid := auth.uid();
    v_expense    public.expenses;
    v_splits_sum numeric(10, 2);
    v_split      public.split_input;
BEGIN
    IF v_caller IS NULL THEN
        RAISE EXCEPTION 'You need to be signed in' USING ERRCODE = '42501';
    END IF;

    IF NOT public.is_group_member(p_group_id) THEN
        RAISE EXCEPTION 'caller is not a member of group %', p_group_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;

    IF NOT public.is_group_member_of(p_group_id, p_paid_by) THEN
        RAISE EXCEPTION 'the named payer is not a member of group %', p_group_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;

    -- DUP-01 replay: this caller already saved this draft in this group.
    IF p_id IS NOT NULL THEN
        SELECT * INTO v_expense FROM public.expenses
         WHERE id = p_id AND created_by = v_caller AND group_id = p_group_id;
        IF FOUND THEN
            RETURN v_expense;
        END IF;
    END IF;

    SELECT COALESCE(SUM(s.amount), 0) INTO v_splits_sum FROM unnest(p_splits) AS s;
    IF ROUND(v_splits_sum, 2) <> ROUND(p_amount, 2) THEN
        RAISE EXCEPTION 'split amounts (%) do not sum to expense total (%)', v_splits_sum, p_amount
            USING ERRCODE = 'check_violation';
    END IF;

    BEGIN
        INSERT INTO public.expenses (
            id, group_id, paid_by, created_by, amount, title, category, currency, notes, receipt_url,
            original_amount, original_currency, recurrence, next_occurrence_date
        ) VALUES (
            COALESCE(p_id, gen_random_uuid()), p_group_id, p_paid_by, v_caller, p_amount, p_title,
            p_category, p_currency, p_notes, p_receipt_url, p_original_amount, p_original_currency,
            p_recurrence, p_next_occurrence_date
        ) RETURNING * INTO v_expense;
    EXCEPTION WHEN unique_violation THEN
        -- A concurrent call with the same draft id won the race. Return its row if it is ours;
        -- otherwise the id belongs to someone else and the violation stands.
        SELECT * INTO v_expense FROM public.expenses
         WHERE id = p_id AND created_by = v_caller AND group_id = p_group_id;
        IF FOUND THEN
            RETURN v_expense;
        END IF;
        RAISE;
    END;

    FOREACH v_split IN ARRAY p_splits LOOP
        INSERT INTO public.splits (expense_id, user_id, amount)
        VALUES (v_expense.id, v_split.user_id, v_split.amount);
    END LOOP;

    RETURN v_expense;
END;
$$;

-- Supabase's default privileges grant EXECUTE to anon explicitly; revoking from PUBLIC does not
-- remove it (rule 12). Name anon.
revoke execute on function public.add_expense_with_splits(
    uuid, uuid, numeric, text, text, text, text, text, public.split_input[],
    numeric, text, text, timestamptz, uuid) from public, anon;
grant execute on function public.add_expense_with_splits(
    uuid, uuid, numeric, text, text, text, text, text, public.split_input[],
    numeric, text, text, timestamptz, uuid) to authenticated, service_role;

notify pgrst, 'reload schema';
