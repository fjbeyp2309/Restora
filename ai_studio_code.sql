CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ============================================================
-- 1. TABLES PRINCIPALES
-- ============================================================

CREATE TABLE IF NOT EXISTS public.profiles (
  id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  email TEXT NOT NULL,
  full_name TEXT,
  theme TEXT NOT NULL DEFAULT 'light' CHECK (theme IN ('light', 'dark')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.restaurants (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(trim(name)) >= 2),
  slug TEXT NOT NULL UNIQUE,
  address TEXT,
  phone TEXT,
  opening_hours TEXT DEFAULT 'Mar–Dim : 12h00–14h30 / 19h00–22h30',
  auto_reply_enabled BOOLEAN NOT NULL DEFAULT true,
  plan TEXT NOT NULL DEFAULT 'starter' CHECK (plan IN ('starter', 'premium', 'business')),
  subscription_status TEXT NOT NULL DEFAULT 'inactive'
    CHECK (subscription_status IN ('inactive', 'trialing', 'active', 'past_due', 'canceled', 'incomplete')),
  stripe_customer_id TEXT UNIQUE,
  stripe_subscription_id TEXT UNIQUE,
  current_period_end TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.ingredients (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  restaurant_id UUID NOT NULL REFERENCES public.restaurants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  unit TEXT NOT NULL DEFAULT 'pièce',
  qty NUMERIC(12, 2) NOT NULL DEFAULT 0 CHECK (qty >= 0),
  threshold NUMERIC(12, 2) NOT NULL DEFAULT 5 CHECK (threshold >= 0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.menu_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  restaurant_id UUID NOT NULL REFERENCES public.restaurants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  category TEXT NOT NULL DEFAULT 'Plats',
  price NUMERIC(10, 2) NOT NULL CHECK (price >= 0),
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.menu_item_ingredients (
  menu_item_id UUID NOT NULL REFERENCES public.menu_items(id) ON DELETE CASCADE,
  ingredient_id UUID NOT NULL REFERENCES public.ingredients(id) ON DELETE CASCADE,
  qty_required NUMERIC(10, 2) NOT NULL CHECK (qty_required > 0),
  PRIMARY KEY (menu_item_id, ingredient_id)
);

CREATE TABLE IF NOT EXISTS public.orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  restaurant_id UUID NOT NULL REFERENCES public.restaurants(id) ON DELETE CASCADE,
  order_number TEXT NOT NULL,
  customer_name TEXT NOT NULL,
  mode TEXT NOT NULL DEFAULT 'Sur place' CHECK (mode IN ('Sur place', 'À emporter', 'Livraison')),
  status TEXT NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'preparing', 'ready', 'completed', 'canceled')),
  total NUMERIC(10, 2) NOT NULL DEFAULT 0 CHECK (total >= 0),
  stock_deducted BOOLEAN NOT NULL DEFAULT false,
  stock_restored BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.order_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  restaurant_id UUID NOT NULL REFERENCES public.restaurants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  menu_item_id UUID REFERENCES public.menu_items(id) ON DELETE SET NULL,
  item_name TEXT NOT NULL,
  unit_price NUMERIC(10, 2) NOT NULL CHECK (unit_price >= 0),
  qty INTEGER NOT NULL CHECK (qty > 0)
);

CREATE TABLE IF NOT EXISTS public.stock_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  restaurant_id UUID NOT NULL REFERENCES public.restaurants(id) ON DELETE CASCADE,
  log_type TEXT NOT NULL,
  note TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.tables (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  restaurant_id UUID NOT NULL REFERENCES public.restaurants(id) ON DELETE CASCADE,
  label TEXT NOT NULL,
  zone TEXT NOT NULL DEFAULT 'Salle',
  capacity INTEGER NOT NULL DEFAULT 2 CHECK (capacity >= 1 AND capacity <= 40),
  status TEXT NOT NULL DEFAULT 'available' CHECK (status IN ('available', 'occupied', 'reserved', 'cleaning')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.reservations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  restaurant_id UUID NOT NULL REFERENCES public.restaurants(id) ON DELETE CASCADE,
  customer_name TEXT NOT NULL,
  party_size INTEGER NOT NULL CHECK (party_size >= 1 AND party_size <= 60),
  reserved_for TIMESTAMPTZ NOT NULL,
  phone TEXT,
  status TEXT NOT NULL DEFAULT 'Confirmée' CHECK (status IN ('En attente', 'Confirmée', 'Annulée', 'Terminée')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.messages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  restaurant_id UUID NOT NULL REFERENCES public.restaurants(id) ON DELETE CASCADE,
  customer_name TEXT NOT NULL,
  category TEXT NOT NULL DEFAULT 'Général',
  body TEXT NOT NULL,
  reply TEXT,
  source TEXT NOT NULL DEFAULT 'En attente' CHECK (source IN ('Auto', 'Équipe', 'En attente')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.expenses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  restaurant_id UUID NOT NULL REFERENCES public.restaurants(id) ON DELETE CASCADE,
  label TEXT NOT NULL,
  amount NUMERIC(10, 2) NOT NULL CHECK (amount > 0),
  spent_at DATE NOT NULL DEFAULT CURRENT_DATE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Table d'idempotence des webhooks Stripe (accès service_role uniquement)
CREATE TABLE IF NOT EXISTS public.stripe_webhook_events (
  event_id TEXT PRIMARY KEY,
  event_type TEXT NOT NULL,
  processed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Index de performance multi-tenant
CREATE INDEX IF NOT EXISTS idx_restaurants_owner ON public.restaurants(owner_id);
CREATE INDEX IF NOT EXISTS idx_ingredients_rest ON public.ingredients(restaurant_id);
CREATE INDEX IF NOT EXISTS idx_menu_items_rest ON public.menu_items(restaurant_id);
CREATE INDEX IF NOT EXISTS idx_orders_rest_created ON public.orders(restaurant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_order_items_order ON public.order_items(order_id);
CREATE INDEX IF NOT EXISTS idx_stock_logs_rest ON public.stock_logs(restaurant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_tables_rest ON public.tables(restaurant_id);
CREATE INDEX IF NOT EXISTS idx_reservations_rest ON public.reservations(restaurant_id, reserved_for);
CREATE INDEX IF NOT EXISTS idx_messages_rest ON public.messages(restaurant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_expenses_rest ON public.expenses(restaurant_id, spent_at DESC);

-- ============================================================
-- 2. FONCTIONS UTILITAIRES & TRIGGERS
-- ============================================================

CREATE OR REPLACE FUNCTION public.current_restaurant_ids()
RETURNS SETOF UUID
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT id FROM public.restaurants WHERE owner_id = auth.uid();
$$;

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.profiles (id, email, full_name)
  VALUES (
    NEW.id,
    NEW.email,
    COALESCE(NEW.raw_user_meta_data->>'full_name', split_part(NEW.email, '@', 1))
  )
  ON CONFLICT (id) DO NOTHING;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

-- Empêche un client authentifié de modifier son abonnement ou ses identifiants Stripe
CREATE OR REPLACE FUNCTION public.protect_restaurant_billing()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
  IF current_setting('request.jwt.claim.role', true) = 'authenticated' THEN
    IF NEW.owner_id IS DISTINCT FROM OLD.owner_id
       OR NEW.plan IS DISTINCT FROM OLD.plan
       OR NEW.subscription_status IS DISTINCT FROM OLD.subscription_status
       OR NEW.stripe_customer_id IS DISTINCT FROM OLD.stripe_customer_id
       OR NEW.stripe_subscription_id IS DISTINCT FROM OLD.stripe_subscription_id
       OR NEW.current_period_end IS DISTINCT FROM OLD.current_period_end THEN
      RAISE EXCEPTION 'Les informations d''abonnement ne peuvent être modifiées que par le serveur de paiement.';
    END IF;
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_protect_restaurant_billing ON public.restaurants;
CREATE TRIGGER trg_protect_restaurant_billing
  BEFORE UPDATE ON public.restaurants
  FOR EACH ROW EXECUTE FUNCTION public.protect_restaurant_billing();

-- ============================================================
-- 3. ROW LEVEL SECURITY (RLS) — ISOLATION STRICTE
-- ============================================================

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.restaurants ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.ingredients ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.menu_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.menu_item_ingredients ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.order_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tables ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.reservations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.expenses ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stripe_webhook_events ENABLE ROW LEVEL SECURITY;

-- Profiles : uniquement son propre profil
CREATE POLICY "profiles_select_own" ON public.profiles FOR SELECT USING (id = auth.uid());
CREATE POLICY "profiles_update_own" ON public.profiles FOR UPDATE USING (id = auth.uid()) WITH CHECK (id = auth.uid());

-- Restaurants : uniquement le propriétaire
CREATE POLICY "restaurants_select_own" ON public.restaurants FOR SELECT USING (owner_id = auth.uid());
CREATE POLICY "restaurants_insert_own" ON public.restaurants FOR INSERT
  WITH CHECK (
    owner_id = auth.uid()
    AND plan = 'starter'
    AND subscription_status = 'inactive'
    AND stripe_customer_id IS NULL
    AND stripe_subscription_id IS NULL
  );
CREATE POLICY "restaurants_update_own" ON public.restaurants FOR UPDATE USING (owner_id = auth.uid()) WITH CHECK (owner_id = auth.uid());
CREATE POLICY "restaurants_delete_own" ON public.restaurants FOR DELETE USING (owner_id = auth.uid());

-- Recettes (menu_item_ingredients)
CREATE POLICY "recipes_all_own" ON public.menu_item_ingredients FOR ALL
  USING (
    EXISTS (
      SELECT 1 FROM public.menu_items m
      WHERE m.id = menu_item_id AND m.restaurant_id IN (SELECT public.current_restaurant_ids())
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.menu_items m
      WHERE m.id = menu_item_id AND m.restaurant_id IN (SELECT public.current_restaurant_ids())
    )
    AND EXISTS (
      SELECT 1 FROM public.ingredients i
      WHERE i.id = ingredient_id AND i.restaurant_id IN (SELECT public.current_restaurant_ids())
    )
  );

-- Politiques uniformes par restaurant_id
DO $$
DECLARE
  tbl TEXT;
BEGIN
  FOREACH tbl IN ARRAY ARRAY[
    'ingredients', 'menu_items', 'orders', 'order_items',
    'stock_logs', 'tables', 'reservations', 'messages', 'expenses'
  ] LOOP
    EXECUTE format(
      'CREATE POLICY %I ON public.%I FOR ALL USING (restaurant_id IN (SELECT public.current_restaurant_ids())) WITH CHECK (restaurant_id IN (SELECT public.current_restaurant_ids()))',
      tbl || '_tenant_isolation',
      tbl
    );
  END LOOP;
END $$;

-- Aucun accès client sur stripe_webhook_events (service_role uniquement)
REVOKE ALL ON public.stripe_webhook_events FROM anon, authenticated;

-- ============================================================
-- 4. FONCTIONS ATOMIQUES (STOCKS & COMMANDES CÔTÉ SERVEUR)
-- ============================================================

CREATE OR REPLACE FUNCTION public.create_order_atomic(
  p_restaurant_id UUID,
  p_customer_name TEXT,
  p_mode TEXT,
  p_items JSONB
)
RETURNS public.orders
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order public.orders;
  v_total NUMERIC(10, 2) := 0;
  v_count INTEGER;
  v_num TEXT;
  v_req RECORD;
  v_line RECORD;
  v_ing RECORD;
  v_menu RECORD;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.restaurants WHERE id = p_restaurant_id AND owner_id = auth.uid()
  ) THEN
    RAISE EXCEPTION 'Accès refusé à cet établissement.';
  END IF;

  IF p_mode NOT IN ('Sur place', 'À emporter', 'Livraison') THEN
    RAISE EXCEPTION 'Mode de commande invalide.';
  END IF;

  IF jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'La commande doit contenir au moins un produit.';
  END IF;

  -- Vérification des stocks disponibles selon les recettes (avec verrou FOR UPDATE)
  FOR v_req IN
    SELECT r.ingredient_id, SUM(r.qty_required * (elem->>'qty')::INTEGER) AS needed
    FROM jsonb_array_elements(p_items) AS elem
    JOIN public.menu_items m
      ON m.id = (elem->>'menu_item_id')::UUID
     AND m.restaurant_id = p_restaurant_id
     AND m.active = true
    JOIN public.menu_item_ingredients r ON r.menu_item_id = m.id
    WHERE (elem->>'qty')::INTEGER > 0
    GROUP BY r.ingredient_id
  LOOP
    SELECT * INTO v_ing FROM public.ingredients
    WHERE id = v_req.ingredient_id AND restaurant_id = p_restaurant_id
    FOR UPDATE;

    IF NOT FOUND OR v_ing.qty < v_req.needed THEN
      RAISE EXCEPTION 'Stock insuffisant pour %. Disponible : % %.',
        COALESCE(v_ing.name, 'ingrédient'),
        COALESCE(v_ing.qty, 0),
        COALESCE(v_ing.unit, '');
    END IF;
  END LOOP;

  -- Calcul du total depuis les prix officiels en base (jamais depuis le client)
  SELECT COUNT(*) + 101 INTO v_count FROM public.orders WHERE restaurant_id = p_restaurant_id;
  v_num := 'CMD-' || v_count;

  INSERT INTO public.orders (restaurant_id, order_number, customer_name, mode, status, total)
  VALUES (p_restaurant_id, v_num, COALESCE(NULLIF(trim(p_customer_name), ''), 'Client comptoir'), p_mode, 'new', 0)
  RETURNING * INTO v_order;

  FOR v_line IN
    SELECT (elem->>'menu_item_id')::UUID AS menu_item_id, (elem->>'qty')::INTEGER AS qty
    FROM jsonb_array_elements(p_items) AS elem
  LOOP
    IF v_line.qty <= 0 THEN
      RAISE EXCEPTION 'Quantité invalide.';
    END IF;

    SELECT * INTO v_menu FROM public.menu_items
    WHERE id = v_line.menu_item_id AND restaurant_id = p_restaurant_id AND active = true;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Produit introuvable ou inactif.';
    END IF;

    INSERT INTO public.order_items (restaurant_id, order_id, menu_item_id, item_name, unit_price, qty)
    VALUES (p_restaurant_id, v_order.id, v_menu.id, v_menu.name, v_menu.price, v_line.qty);

    v_total := v_total + (v_menu.price * v_line.qty);
  END LOOP;

  UPDATE public.orders SET total = v_total WHERE id = v_order.id RETURNING * INTO v_order;
  RETURN v_order;
END;
$$;

CREATE OR REPLACE FUNCTION public.complete_order_atomic(p_order_id UUID)
RETURNS public.orders
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order public.orders;
  v_req RECORD;
  v_ing RECORD;
BEGIN
  SELECT o.* INTO v_order
  FROM public.orders o
  JOIN public.restaurants r ON r.id = o.restaurant_id
  WHERE o.id = p_order_id AND r.owner_id = auth.uid()
  FOR UPDATE OF o;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable.';
  END IF;

  IF v_order.status = 'canceled' THEN
    RAISE EXCEPTION 'Une commande annulée ne peut pas être clôturée.';
  END IF;

  IF NOT v_order.stock_deducted THEN
    FOR v_req IN
      SELECT r.ingredient_id, SUM(r.qty_required * oi.qty) AS needed
      FROM public.order_items oi
      JOIN public.menu_item_ingredients r ON r.menu_item_id = oi.menu_item_id
      WHERE oi.order_id = p_order_id
      GROUP BY r.ingredient_id
    LOOP
      SELECT * INTO v_ing FROM public.ingredients
      WHERE id = v_req.ingredient_id AND restaurant_id = v_order.restaurant_id
      FOR UPDATE;

      IF NOT FOUND OR v_ing.qty < v_req.needed THEN
        RAISE EXCEPTION 'Impossible de clôturer : stock insuffisant pour %.', COALESCE(v_ing.name, 'ingrédient');
      END IF;

      UPDATE public.ingredients SET qty = qty - v_req.needed WHERE id = v_ing.id;
    END LOOP;

    INSERT INTO public.stock_logs (restaurant_id, log_type, note)
    VALUES (v_order.restaurant_id, 'Déduction commande', v_order.order_number || ' clôturée — stock déduit une seule fois.');

    UPDATE public.orders
    SET status = 'completed', stock_deducted = true
    WHERE id = p_order_id
    RETURNING * INTO v_order;
  ELSE
    UPDATE public.orders SET status = 'completed' WHERE id = p_order_id RETURNING * INTO v_order;
  END IF;

  RETURN v_order;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_order_atomic(p_order_id UUID)
RETURNS public.orders
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order public.orders;
  v_req RECORD;
BEGIN
  SELECT o.* INTO v_order
  FROM public.orders o
  JOIN public.restaurants r ON r.id = o.restaurant_id
  WHERE o.id = p_order_id AND r.owner_id = auth.uid()
  FOR UPDATE OF o;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable.';
  END IF;

  IF v_order.stock_deducted AND NOT v_order.stock_restored THEN
    FOR v_req IN
      SELECT r.ingredient_id, SUM(r.qty_required * oi.qty) AS restore_qty
      FROM public.order_items oi
      JOIN public.menu_item_ingredients r ON r.menu_item_id = oi.menu_item_id
      WHERE oi.order_id = p_order_id
      GROUP BY r.ingredient_id
    LOOP
      UPDATE public.ingredients
      SET qty = qty + v_req.restore_qty
      WHERE id = v_req.ingredient_id AND restaurant_id = v_order.restaurant_id;
    END LOOP;

    INSERT INTO public.stock_logs (restaurant_id, log_type, note)
    VALUES (v_order.restaurant_id, 'Restauration annulation', v_order.order_number || ' annulée — stock restitué.');

    UPDATE public.orders
    SET status = 'canceled', stock_restored = true
    WHERE id = p_order_id
    RETURNING * INTO v_order;
  ELSE
    UPDATE public.orders SET status = 'canceled' WHERE id = p_order_id RETURNING * INTO v_order;
  END IF;

  RETURN v_order;
END;
$$;

GRANT EXECUTE ON FUNCTION public.create_order_atomic(UUID, TEXT, TEXT, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION public.complete_order_atomic(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_order_atomic(UUID) TO authenticated;