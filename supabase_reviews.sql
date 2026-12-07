create table if not exists public.product_reviews (
  product_id text not null,
  reviewer_id uuid not null references auth.users (id) on delete cascade,
  reviewer_name text not null check (char_length(trim(reviewer_name)) between 1 and 80),
  rating smallint not null check (rating between 1 and 5),
  comment text not null check (char_length(trim(comment)) between 1 and 1000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (product_id, reviewer_id)
);

create index if not exists product_reviews_product_created_idx
  on public.product_reviews (product_id, created_at desc);

alter table public.product_reviews enable row level security;

grant select on public.product_reviews to anon, authenticated;
grant insert, update, delete on public.product_reviews to authenticated;

drop policy if exists "product_reviews_read_public" on public.product_reviews;
create policy "product_reviews_read_public"
  on public.product_reviews for select
  to anon, authenticated
  using (true);

drop policy if exists "product_reviews_insert_own" on public.product_reviews;
create policy "product_reviews_insert_own"
  on public.product_reviews for insert
  to authenticated
  with check (reviewer_id = (select auth.uid()));

drop policy if exists "product_reviews_update_own" on public.product_reviews;
create policy "product_reviews_update_own"
  on public.product_reviews for update
  to authenticated
  using (reviewer_id = (select auth.uid()))
  with check (reviewer_id = (select auth.uid()));

drop policy if exists "product_reviews_delete_own" on public.product_reviews;
create policy "product_reviews_delete_own"
  on public.product_reviews for delete
  to authenticated
  using (reviewer_id = (select auth.uid()));
