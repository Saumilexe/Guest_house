BEGIN;

UPDATE public.houses
SET data = data - 'price'
WHERE data ? 'price';

COMMIT;
