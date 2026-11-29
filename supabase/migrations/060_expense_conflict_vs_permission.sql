-- 060_expense_conflict_vs_permission.sql — EDIT-04 (2026-11-29)
--
-- A permission refusal was reported as an edit conflict. When the guarded UPDATE matched no row,
-- 051 raised XB409 "This expense was changed by someone else" whenever the row still EXISTED. The
-- existence check reads under SELECT RLS (any group member); the UPDATE runs under UPDATE RLS
-- (paid_by or created_by only, migration 055). So any member editing an expense they neither paid
-- nor recorded got a false conflict. Found on the owner's phone: "Chum", never edited since
-- 2026-08-26, reported as changed by "Someone". Live since 1.6, which first sent a token.
--
-- Fix: classify by the token. Row present with a DIFFERENT updated_at -> XB409 (real conflict).
-- Otherwise -> the existing "not found, or you do not have permission" error (P0001, unchanged),
-- which every shipped client already renders as its message.
--
-- CREATE OR REPLACE, deliberately: the argument list, all 9 parameter defaults and the return type
-- are copied VERBATIM from the live pg_get_functiondef, so this replaces the one overload in place
-- and keeps its ACL (postgres, authenticated, service_role; no anon). Dropping a default would
-- reintroduce SPLIT-04 (PGRST202); see BOOK-01's 42P13 near-miss.
--
-- The 1.8 client also classifies this itself (AppError.classifyEditRefusal) and hides Edit for
-- non-modifiers; this migration is what fixes clients on 1.6 and 1.7.

CREATE OR REPLACE FUNCTION public.update_expense_with_splits(p_expense_id uuid, p_title text, p_amount numeric, p_currency text, p_category text, p_notes text DEFAULT NULL::text, p_paid_by uuid DEFAULT NULL::uuid, p_splits split_input[] DEFAULT NULL::split_input[], p_expected_updated_at timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS expenses
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
DECLARE
    v_expense public.expenses%ROWTYPE;
    v_sum     numeric;
BEGIN
    IF p_splits IS NULL OR array_length(p_splits, 1) IS NULL THEN
        RAISE EXCEPTION 'An expense must have at least one split';
    END IF;

    SELECT coalesce(sum(s.amount), 0) INTO v_sum FROM unnest(p_splits) AS s;
    IF round(v_sum, 2) <> round(p_amount, 2) THEN
        RAISE EXCEPTION 'Splits sum to % but the expense is %', v_sum, p_amount;
    END IF;

    UPDATE public.expenses
       SET title      = p_title,
           amount     = p_amount,
           currency   = p_currency,
           category   = p_category,
           notes      = p_notes,
           paid_by    = p_paid_by,
           updated_at = now(),
           updated_by = auth.uid()
     WHERE id = p_expense_id
       AND (p_expected_updated_at IS NULL OR updated_at = p_expected_updated_at)
    RETURNING * INTO v_expense;

    IF v_expense.id IS NULL THEN
        -- Distinguish "someone else changed it" from "gone, or RLS refused it". Without this
        -- branch a conflict is indistinguishable from a permission failure and the client cannot
        -- offer a reload. The EXISTS runs in the same transaction as the UPDATE, so the two
        -- cannot disagree.
        -- 060 (EDIT-04): test the TOKEN, not mere existence. This EXISTS reads under SELECT RLS
        -- (any member) while the UPDATE ran under UPDATE RLS (payer or recorder only), so a member
        -- editing someone else's expense used to land here and be told it "was changed by someone
        -- else" with nothing changed. Only a row whose token has moved is a conflict.
        IF p_expected_updated_at IS NOT NULL
           AND EXISTS (SELECT 1 FROM public.expenses
                        WHERE id = p_expense_id
                          AND updated_at IS DISTINCT FROM p_expected_updated_at) THEN
            RAISE EXCEPTION 'This expense was changed by someone else'
                USING ERRCODE = 'XB409';
        END IF;
        RAISE EXCEPTION 'Expense not found, or you do not have permission to edit it';
    END IF;

    DELETE FROM public.splits WHERE expense_id = p_expense_id;

    INSERT INTO public.splits (expense_id, user_id, amount)
    SELECT p_expense_id, s.user_id, s.amount FROM unnest(p_splits) AS s;

    RETURN v_expense;
END;
$function$;
