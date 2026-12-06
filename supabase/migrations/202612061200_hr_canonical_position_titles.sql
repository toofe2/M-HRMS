-- HR's selected position is authoritative. Keep the legacy display field in sync
-- for payroll and other existing readers; existing procurement triggers consume it.
BEGIN;

CREATE OR REPLACE FUNCTION public.hr_sync_profile_position_title()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NEW.position_id IS NOT NULL THEN
    SELECT p.title INTO NEW.position FROM public.positions p WHERE p.id = NEW.position_id;
    -- The existing foreign key rejects an unknown position_id.
  ELSIF TG_OP = 'UPDATE' THEN
    IF OLD.position_id IS NOT NULL THEN NEW.position := NULL; END IF;
  END IF;
  -- Preserve free-text titles on legacy profiles with no selected position.
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.hr_sync_profile_position_title() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS hr_profile_position_title ON public.profiles;
CREATE TRIGGER hr_profile_position_title
BEFORE INSERT OR UPDATE OF position_id, position ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.hr_sync_profile_position_title();

CREATE OR REPLACE FUNCTION public.hr_propagate_position_title()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF OLD.title IS DISTINCT FROM NEW.title THEN
    UPDATE public.profiles SET position = NEW.title
    WHERE position_id = NEW.id AND position IS DISTINCT FROM NEW.title;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.hr_propagate_position_title() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS hr_position_title_propagation ON public.positions;
CREATE TRIGGER hr_position_title_propagation
AFTER UPDATE OF title ON public.positions
FOR EACH ROW EXECUTE FUNCTION public.hr_propagate_position_title();

-- Repair the display field only. Do not change assignments or historical forms.
-- Existing HR -> procurement synchronization must not overwrite unrelated person
-- details when this update changes only a title. Preserve its insert/name behavior.
CREATE OR REPLACE FUNCTION public.sync_profile_to_procurement_people()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE v_job_title text; v_display_name text;
BEGIN
  SELECT pos.title INTO v_job_title FROM public.positions pos WHERE pos.id = NEW.position_id;
  v_job_title := coalesce(v_job_title, NEW.position);
  IF TG_OP = 'UPDATE' THEN
    IF ROW(NEW.first_name, NEW.last_name, NEW.email, NEW.department)
      IS NOT DISTINCT FROM ROW(OLD.first_name, OLD.last_name, OLD.email, OLD.department) THEN
      UPDATE public.procurement_people SET job_title = v_job_title, updated_at = now()
      WHERE auth_user_id = NEW.id;
      IF FOUND THEN RETURN NEW; END IF;
    END IF;
  END IF;
  v_display_name := nullif(trim(coalesce(NEW.first_name, '') || ' ' || coalesce(NEW.last_name, '')), '');
  v_display_name := coalesce(v_display_name, NEW.email, 'User');
  UPDATE public.procurement_people SET
    auth_user_id = NEW.id, email = NEW.email,
    first_name = coalesce(NEW.first_name, ''), last_name = coalesce(NEW.last_name, ''),
    display_name = v_display_name, job_title = v_job_title, department = NEW.department, updated_at = now()
  WHERE auth_user_id = NEW.id OR lower(email) = lower(NEW.email);
  IF NOT FOUND THEN
    INSERT INTO public.procurement_people(auth_user_id, email, first_name, last_name,
      display_name, job_title, department, active, login_status, created_at, updated_at)
    VALUES (NEW.id, NEW.email, coalesce(NEW.first_name, ''), coalesce(NEW.last_name, ''),
      v_display_name, v_job_title, NEW.department, true, 'active', now(), now());
  END IF;
  RETURN NEW;
END;
$$;

UPDATE public.profiles p SET position = pos.title
FROM public.positions pos
WHERE pos.id = p.position_id AND p.position IS DISTINCT FROM pos.title;

COMMIT;

