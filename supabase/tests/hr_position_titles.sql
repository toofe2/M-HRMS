-- Run after the migration. All test writes are rolled back.
BEGIN;
DO $$
DECLARE
  test_id uuid;
  test_position uuid;
  department uuid;
  original_title text;
  person_before jsonb;
BEGIN
  SELECT id INTO STRICT test_id FROM public.profiles WHERE email = 'test2@test.com';
  SELECT to_jsonb(p) - ARRAY['job_title', 'updated_at'] INTO person_before
  FROM public.procurement_people p WHERE auth_user_id = test_id;
  SELECT department_id INTO department FROM public.positions LIMIT 1;
  INSERT INTO public.positions(title, department_id)
  VALUES ('TEST ONLY - title synchronization', department) RETURNING id INTO test_position;

  UPDATE public.profiles SET position_id = test_position WHERE id = test_id;
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = test_id
    AND position = 'TEST ONLY - title synchronization') THEN
    RAISE EXCEPTION 'Selected title did not reach the HR display field';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.procurement_people WHERE auth_user_id = test_id
    AND job_title = 'TEST ONLY - title synchronization') THEN
    RAISE EXCEPTION 'Selected title did not reach procurement';
  END IF;
  IF (SELECT to_jsonb(p) - ARRAY['job_title', 'updated_at'] FROM public.procurement_people p
    WHERE auth_user_id = test_id) IS DISTINCT FROM person_before THEN
    RAISE EXCEPTION 'Changing a title overwrote unrelated person details';
  END IF;

  UPDATE public.profiles SET position = 'Stale client value' WHERE id = test_id;
  SELECT position INTO original_title FROM public.profiles WHERE id = test_id;
  IF original_title <> 'TEST ONLY - title synchronization' THEN
    RAISE EXCEPTION 'A stale legacy value overrode the selected position';
  END IF;

  UPDATE public.positions SET title = 'TEST ONLY - renamed title' WHERE id = test_position;
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = test_id
    AND position = 'TEST ONLY - renamed title') OR NOT EXISTS
    (SELECT 1 FROM public.procurement_people WHERE auth_user_id = test_id
    AND job_title = 'TEST ONLY - renamed title') THEN
    RAISE EXCEPTION 'Renamed title did not propagate to HR and procurement';
  END IF;

  UPDATE public.profiles SET position_id = NULL WHERE id = test_id;
  IF EXISTS (SELECT 1 FROM public.profiles WHERE id = test_id AND position IS NOT NULL)
    OR EXISTS (SELECT 1 FROM public.procurement_people WHERE auth_user_id = test_id AND job_title IS NOT NULL) THEN
    RAISE EXCEPTION 'Cleared assignment kept the previous title';
  END IF;

  UPDATE public.profiles SET position = 'TEST ONLY - legacy free text' WHERE id = test_id;
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = test_id
    AND position = 'TEST ONLY - legacy free text') THEN
    RAISE EXCEPTION 'Legacy profile compatibility failed';
  END IF;
END;
$$;
ROLLBACK;
SELECT 'PASS: assignment, stale-value protection, rename, clearing, legacy compatibility; all test writes rolled back' AS result;

