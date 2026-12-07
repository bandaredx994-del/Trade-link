create table if not exists public.profiles (
  user_id uuid primary key references auth.users (id) on delete cascade,
  account_type text not null check (account_type in ('buyer', 'seller')),
  display_name text not null check (char_length(trim(display_name)) between 1 and 80),
  created_at timestamptz not null default now()
);

alter table public.profiles enable row level security;
grant select on public.profiles to anon, authenticated;

drop policy if exists "profiles_read_public" on public.profiles;
create policy "profiles_read_public"
  on public.profiles for select
  to anon, authenticated
  using (true);

create or replace function public.handle_new_marketplace_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (user_id, account_type, display_name)
  values (
    new.id,
    case when new.raw_user_meta_data ->> 'account_type' = 'seller' then 'seller' else 'buyer' end,
    coalesce(nullif(trim(new.raw_user_meta_data ->> 'display_name'), ''), split_part(new.email, '@', 1), 'Trade Link member')
  )
  on conflict (user_id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created_marketplace_profile on auth.users;
create trigger on_auth_user_created_marketplace_profile
  after insert on auth.users
  for each row execute function public.handle_new_marketplace_user();

insert into public.profiles (user_id, account_type, display_name)
select
  id,
  case when raw_user_meta_data ->> 'account_type' = 'seller' then 'seller' else 'buyer' end,
  coalesce(nullif(trim(raw_user_meta_data ->> 'display_name'), ''), split_part(email, '@', 1), 'Trade Link member')
from auth.users
on conflict (user_id) do nothing;

create table if not exists public.marketplace_listings (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles (user_id) on delete cascade,
  title text not null check (char_length(trim(title)) between 1 and 70),
  category text not null default '' check (char_length(category) <= 40),
  listing_type text not null check (listing_type in ('Product', 'Service', 'Venue')),
  price numeric(12, 2) not null check (price >= 0),
  unit text not null default '',
  location text not null check (char_length(trim(location)) between 1 and 120),
  seller_name text not null check (char_length(trim(seller_name)) between 1 and 120),
  description text not null default '' check (char_length(description) <= 400),
  media_path text,
  media_type text,
  tag text not null default 'New listing' check (char_length(tag) <= 60),
  verified boolean not null default false,
  status text not null default 'active' check (status in ('active', 'archived')),
  created_at timestamptz not null default now()
);

create index if not exists marketplace_listings_active_created_idx
  on public.marketplace_listings (created_at desc)
  where status = 'active';
create index if not exists marketplace_listings_owner_idx
  on public.marketplace_listings (owner_id);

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

alter table public.marketplace_listings enable row level security;
grant select on public.marketplace_listings to anon, authenticated;
revoke insert, update on public.marketplace_listings from authenticated;
grant insert (owner_id, title, category, listing_type, price, unit, location, seller_name, description, media_path, media_type, tag)
  on public.marketplace_listings to authenticated;
grant delete on public.marketplace_listings to authenticated;

drop policy if exists "marketplace_listings_read_active" on public.marketplace_listings;
create policy "marketplace_listings_read_active"
  on public.marketplace_listings for select
  to anon, authenticated
  using (status = 'active' or owner_id = (select auth.uid()));

drop policy if exists "marketplace_listings_insert_seller" on public.marketplace_listings;
create policy "marketplace_listings_insert_seller"
  on public.marketplace_listings for insert
  to authenticated
  with check (
    owner_id = (select auth.uid())
    and exists (
      select 1 from public.profiles p
      where p.user_id = (select auth.uid()) and p.account_type = 'seller'
    )
  );

drop policy if exists "marketplace_listings_update_owner" on public.marketplace_listings;
create policy "marketplace_listings_update_owner"
  on public.marketplace_listings for update
  to authenticated
  using (owner_id = (select auth.uid()))
  with check (
    owner_id = (select auth.uid())
    and exists (
      select 1 from public.profiles p
      where p.user_id = (select auth.uid()) and p.account_type = 'seller'
    )
  );

drop policy if exists "marketplace_listings_delete_owner" on public.marketplace_listings;
create policy "marketplace_listings_delete_owner"
  on public.marketplace_listings for delete
  to authenticated
  using (owner_id = (select auth.uid()));

create table if not exists public.marketplace_favorites (
  user_id uuid not null references public.profiles (user_id) on delete cascade,
  listing_id uuid not null references public.marketplace_listings (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, listing_id)
);

alter table public.marketplace_favorites enable row level security;
grant select, delete on public.marketplace_favorites to authenticated;
revoke insert on public.marketplace_favorites from authenticated;
grant insert (user_id, listing_id) on public.marketplace_favorites to authenticated;

drop policy if exists "marketplace_favorites_read_own" on public.marketplace_favorites;
create policy "marketplace_favorites_read_own"
  on public.marketplace_favorites for select
  to authenticated
  using (user_id = (select auth.uid()));

drop policy if exists "marketplace_favorites_insert_buyer" on public.marketplace_favorites;
create policy "marketplace_favorites_insert_buyer"
  on public.marketplace_favorites for insert
  to authenticated
  with check (
    user_id = (select auth.uid())
    and exists (
      select 1 from public.profiles p
      where p.user_id = (select auth.uid()) and p.account_type = 'buyer'
    )
  );

drop policy if exists "marketplace_favorites_delete_own" on public.marketplace_favorites;
create policy "marketplace_favorites_delete_own"
  on public.marketplace_favorites for delete
  to authenticated
  using (user_id = (select auth.uid()));

create table if not exists public.marketplace_conversations (
  id uuid primary key default gen_random_uuid(),
  listing_id uuid not null references public.marketplace_listings (id) on delete cascade,
  buyer_id uuid not null references public.profiles (user_id) on delete cascade,
  seller_id uuid not null references public.profiles (user_id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (listing_id, buyer_id),
  check (buyer_id <> seller_id)
);

create index if not exists marketplace_conversations_buyer_idx
  on public.marketplace_conversations (buyer_id, created_at desc);
create index if not exists marketplace_conversations_seller_idx
  on public.marketplace_conversations (seller_id, created_at desc);

alter table public.marketplace_conversations enable row level security;
grant select on public.marketplace_conversations to authenticated;

drop policy if exists "marketplace_conversations_read_participant" on public.marketplace_conversations;
create policy "marketplace_conversations_read_participant"
  on public.marketplace_conversations for select
  to authenticated
  using ((select auth.uid()) in (buyer_id, seller_id));

create or replace function public.start_listing_conversation(p_listing_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_seller_id uuid;
  v_conversation_id uuid;
begin
  if v_user_id is null then
    raise exception 'Sign in to contact a seller.';
  end if;

  if not exists (
    select 1 from public.profiles p
    where p.user_id = v_user_id and p.account_type = 'buyer'
  ) then
    raise exception 'Only buyer accounts can start a conversation.';
  end if;

  select l.owner_id into v_seller_id
  from public.marketplace_listings l
  where l.id = p_listing_id and l.status = 'active';

  if v_seller_id is null then
    raise exception 'This listing is no longer available.';
  end if;
  if v_seller_id = v_user_id then
    raise exception 'You cannot message yourself about your own listing.';
  end if;

  insert into public.marketplace_conversations (listing_id, buyer_id, seller_id)
  values (p_listing_id, v_user_id, v_seller_id)
  on conflict (listing_id, buyer_id) do update set listing_id = excluded.listing_id
  returning id into v_conversation_id;

  return v_conversation_id;
end;
$$;

revoke all on function public.start_listing_conversation(uuid) from public, anon;
grant execute on function public.start_listing_conversation(uuid) to authenticated;

create table if not exists public.marketplace_messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.marketplace_conversations (id) on delete cascade,
  sender_id uuid not null references public.profiles (user_id) on delete cascade,
  body text not null check (char_length(trim(body)) between 1 and 4000),
  created_at timestamptz not null default now()
);

create index if not exists marketplace_messages_conversation_created_idx
  on public.marketplace_messages (conversation_id, created_at);

alter table public.marketplace_messages enable row level security;
grant select on public.marketplace_messages to authenticated;
revoke insert on public.marketplace_messages from authenticated;
grant insert (conversation_id, sender_id, body) on public.marketplace_messages to authenticated;

drop policy if exists "marketplace_messages_read_participant" on public.marketplace_messages;
create policy "marketplace_messages_read_participant"
  on public.marketplace_messages for select
  to authenticated
  using (
    exists (
      select 1 from public.marketplace_conversations c
      where c.id = conversation_id
        and (select auth.uid()) in (c.buyer_id, c.seller_id)
    )
  );

drop policy if exists "marketplace_messages_insert_sender" on public.marketplace_messages;
create policy "marketplace_messages_insert_sender"
  on public.marketplace_messages for insert
  to authenticated
  with check (
    sender_id = (select auth.uid())
    and exists (
      select 1 from public.marketplace_conversations c
      where c.id = conversation_id
        and (select auth.uid()) in (c.buyer_id, c.seller_id)
    )
  );

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
    and not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = 'marketplace_messages'
    ) then
    execute 'alter publication supabase_realtime add table public.marketplace_messages';
  end if;
end;
$$;

create table if not exists public.marketplace_bookings (
  id uuid primary key default gen_random_uuid(),
  listing_id uuid not null references public.marketplace_listings (id) on delete cascade,
  requester_id uuid not null references public.profiles (user_id) on delete cascade,
  owner_id uuid not null references public.profiles (user_id) on delete cascade,
  preferred_date date not null,
  guest_count integer not null check (guest_count between 1 and 500),
  contact_email text not null check (char_length(trim(contact_email)) between 3 and 320),
  notes text not null default '' check (char_length(notes) <= 1000),
  status text not null default 'pending' check (status in ('pending', 'accepted', 'declined', 'cancelled')),
  created_at timestamptz not null default now(),
  check (requester_id <> owner_id)
);

create index if not exists marketplace_bookings_requester_idx
  on public.marketplace_bookings (requester_id, created_at desc);
create index if not exists marketplace_bookings_owner_idx
  on public.marketplace_bookings (owner_id, created_at desc);

alter table public.marketplace_bookings enable row level security;
grant select on public.marketplace_bookings to authenticated;
revoke insert, update on public.marketplace_bookings from authenticated;
grant insert (listing_id, requester_id, owner_id, preferred_date, guest_count, contact_email, notes)
  on public.marketplace_bookings to authenticated;
grant update (status) on public.marketplace_bookings to authenticated;

drop policy if exists "marketplace_bookings_read_participant" on public.marketplace_bookings;
create policy "marketplace_bookings_read_participant"
  on public.marketplace_bookings for select
  to authenticated
  using ((select auth.uid()) in (requester_id, owner_id));

drop policy if exists "marketplace_bookings_insert_buyer" on public.marketplace_bookings;
create policy "marketplace_bookings_insert_buyer"
  on public.marketplace_bookings for insert
  to authenticated
  with check (
    requester_id = (select auth.uid())
    and exists (
      select 1 from public.profiles p
      where p.user_id = (select auth.uid()) and p.account_type = 'buyer'
    )
    and exists (
      select 1 from public.marketplace_listings l
      where l.id = marketplace_bookings.listing_id
        and l.owner_id = marketplace_bookings.owner_id
        and l.listing_type = 'Venue'
        and l.status = 'active'
        and l.owner_id <> (select auth.uid())
    )
  );

drop policy if exists "marketplace_bookings_update_owner" on public.marketplace_bookings;
create policy "marketplace_bookings_update_owner"
  on public.marketplace_bookings for update
  to authenticated
  using (owner_id = (select auth.uid()))
  with check (owner_id = (select auth.uid()));

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'listing-media',
  'listing-media',
  true,
  52428800,
  array['image/jpeg', 'image/png', 'image/webp', 'image/gif', 'video/mp4', 'video/webm', 'video/quicktime']
)
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "listing_media_public_read" on storage.objects;
create policy "listing_media_public_read"
  on storage.objects for select
  to anon, authenticated
  using (bucket_id = 'listing-media');

drop policy if exists "listing_media_seller_upload" on storage.objects;
create policy "listing_media_seller_upload"
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'listing-media'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and exists (
      select 1 from public.profiles p
      where p.user_id = (select auth.uid()) and p.account_type = 'seller'
    )
  );

drop policy if exists "listing_media_seller_update" on storage.objects;
create policy "listing_media_seller_update"
  on storage.objects for update
  to authenticated
  using (
    bucket_id = 'listing-media'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  )
  with check (
    bucket_id = 'listing-media'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

drop policy if exists "listing_media_seller_delete" on storage.objects;
create policy "listing_media_seller_delete"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'listing-media'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

drop policy if exists "product_reviews_read_public" on public.product_reviews;
create policy "product_reviews_read_public"
  on public.product_reviews for select
  to anon, authenticated
  using (true);

drop policy if exists "product_reviews_insert_own" on public.product_reviews;
create policy "product_reviews_insert_own"
  on public.product_reviews for insert
  to authenticated
  with check (
    reviewer_id = (select auth.uid())
    and exists (
      select 1 from public.profiles p
      where p.user_id = (select auth.uid())
        and p.account_type = 'buyer'
        and p.display_name = reviewer_name
    )
    and exists (
      select 1 from public.marketplace_listings l
      where l.id::text = product_id
        and l.status = 'active'
        and l.owner_id <> (select auth.uid())
    )
  );

drop policy if exists "product_reviews_update_own" on public.product_reviews;
create policy "product_reviews_update_own"
  on public.product_reviews for update
  to authenticated
  using (reviewer_id = (select auth.uid()))
  with check (
    reviewer_id = (select auth.uid())
    and exists (
      select 1 from public.profiles p
      where p.user_id = (select auth.uid())
        and p.account_type = 'buyer'
        and p.display_name = reviewer_name
    )
    and exists (
      select 1 from public.marketplace_listings l
      where l.id::text = product_id
        and l.status = 'active'
        and l.owner_id <> (select auth.uid())
    )
  );

drop policy if exists "product_reviews_delete_own" on public.product_reviews;
create policy "product_reviews_delete_own"
  on public.product_reviews for delete
  to authenticated
  using (
    reviewer_id = (select auth.uid())
    and exists (
      select 1 from public.profiles p
      where p.user_id = (select auth.uid()) and p.account_type = 'buyer'
    )
  );
