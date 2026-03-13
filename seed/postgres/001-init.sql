CREATE TABLE IF NOT EXISTS public.users (
  id INT PRIMARY KEY,
  name TEXT NOT NULL
);

INSERT INTO public.users (id, name) VALUES
  (1, 'Alice'),
  (2, 'Bob'),
  (3, 'Charlie')
ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name;
