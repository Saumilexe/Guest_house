BEGIN;

CREATE EXTENSION IF NOT EXISTS btree_gist;

CREATE OR REPLACE FUNCTION public.booking_date_from_iso(date_text text)
RETURNS date
LANGUAGE sql
IMMUTABLE
STRICT
PARALLEL SAFE
SET search_path = ''
AS $function$
  SELECT pg_catalog.make_date(
    pg_catalog.substr(date_text, 1, 4)::pg_catalog.int4,
    pg_catalog.substr(date_text, 6, 2)::pg_catalog.int4,
    pg_catalog.substr(date_text, 9, 2)::pg_catalog.int4
  )
$function$;

GRANT EXECUTE ON FUNCTION public.booking_date_from_iso(text) TO authenticated;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.bookings
    WHERE data->>'st' IN ('confirmed', 'blocked')
      AND (
        data->>'hid' IS NULL
        OR data->>'from' IS NULL
        OR data->>'from' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        OR data->>'to' IS NULL
        OR data->>'to' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      )
  ) THEN
    RAISE EXCEPTION
      'Fix active bookings with missing or invalid house and date fields before applying this migration';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.bookings
    WHERE data->>'st' IN ('confirmed', 'blocked')
      AND public.booking_date_from_iso(data->>'from')
          >= public.booking_date_from_iso(data->>'to')
  ) THEN
    RAISE EXCEPTION
      'Fix active bookings whose check-out is not after check-in before applying this migration';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.bookings AS b
    LEFT JOIN public.houses AS h ON h.id = b.data->>'hid'
    WHERE b.data->>'hid' IS NULL OR h.id IS NULL
  ) THEN
    RAISE EXCEPTION
      'Resolve bookings with missing or unknown guest houses before applying this migration';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.bookings AS a
    JOIN public.bookings AS b
      ON a.id < b.id
     AND a.data->>'hid' = b.data->>'hid'
    WHERE a.data->>'st' IN ('confirmed', 'blocked')
      AND b.data->>'st' IN ('confirmed', 'blocked')
      AND daterange(
            public.booking_date_from_iso(a.data->>'from'),
            public.booking_date_from_iso(a.data->>'to'),
            '[)'
          )
          && daterange(
            public.booking_date_from_iso(b.data->>'from'),
            public.booking_date_from_iso(b.data->>'to'),
            '[)'
          )
  ) THEN
    RAISE EXCEPTION
      'Resolve existing overlapping confirmed bookings or blocked dates before applying this migration';
  END IF;
END
$$;

ALTER TABLE public.bookings
  ADD COLUMN house_id text GENERATED ALWAYS AS (data->>'hid') STORED;

ALTER TABLE public.bookings
  ADD CONSTRAINT bookings_house_id_fkey
  FOREIGN KEY (house_id)
  REFERENCES public.houses (id)
  ON DELETE CASCADE;

CREATE INDEX IF NOT EXISTS bookings_house_id_fk_idx
  ON public.bookings (house_id);

ALTER TABLE public.bookings
  ADD CONSTRAINT bookings_no_overlapping_active_dates
  EXCLUDE USING gist (
    (data->>'hid') WITH =,
    daterange(
      public.booking_date_from_iso(data->>'from'),
      public.booking_date_from_iso(data->>'to'),
      '[)'
    ) WITH &&
  )
  WHERE (data->>'st' IN ('confirmed', 'blocked'));

CREATE OR REPLACE FUNCTION public.delete_guest_house(p_house_id text)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  deleted_house_count integer;
BEGIN
  DELETE FROM public.houses
  WHERE id = p_house_id;

  GET DIAGNOSTICS deleted_house_count = ROW_COUNT;
  IF deleted_house_count = 0 THEN
    RAISE EXCEPTION 'Guest house not found or not permitted to delete'
      USING ERRCODE = 'P0002';
  END IF;
END
$function$;

REVOKE ALL ON FUNCTION public.delete_guest_house(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.delete_guest_house(text) TO authenticated;

COMMIT;
