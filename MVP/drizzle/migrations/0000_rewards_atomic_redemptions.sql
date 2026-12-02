CREATE TABLE public.reward_categories (id text PRIMARY KEY, name text NOT NULL);
GRANT SELECT ON public.reward_categories TO authenticated;
GRANT ALL ON public.reward_categories TO service_role;
ALTER TABLE public.reward_categories ENABLE ROW LEVEL SECURITY;
CREATE POLICY "staff read reward categories" ON public.reward_categories FOR SELECT TO authenticated USING (public.is_staff(auth.uid()));
INSERT INTO public.reward_categories VALUES ('transporte','Transporte público'),('supermercado','Supermercados'),('faculdade','Faculdade');

CREATE TABLE public.rewards (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), category_id text NOT NULL REFERENCES public.reward_categories(id), title text NOT NULL,
 description text NOT NULL DEFAULT '', conditions text NOT NULL DEFAULT '', cost_points integer NOT NULL DEFAULT 200 CHECK (cost_points >= 200),
 discount_brl numeric CHECK (discount_brl IS NULL OR discount_brl >= 0), stock integer NOT NULL DEFAULT 0 CHECK (stock >= 0),
 active boolean NOT NULL DEFAULT false, validity_days integer CHECK (validity_days IS NULL OR validity_days BETWEEN 1 AND 3650),
 image_url text, authorized_operation boolean NOT NULL DEFAULT false, created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT,INSERT,UPDATE ON public.rewards TO authenticated;
GRANT ALL ON public.rewards TO service_role;
ALTER TABLE public.rewards ENABLE ROW LEVEL SECURITY;
CREATE POLICY "staff read rewards" ON public.rewards FOR SELECT TO authenticated USING (public.is_staff(auth.uid()));
CREATE POLICY "admin create rewards" ON public.rewards FOR INSERT TO authenticated WITH CHECK (public.has_role(auth.uid(),'admin'));
CREATE POLICY "admin edit rewards" ON public.rewards FOR UPDATE TO authenticated USING (public.has_role(auth.uid(),'admin')) WITH CHECK (public.has_role(auth.uid(),'admin'));
CREATE FUNCTION public.validate_reward() RETURNS trigger LANGUAGE plpgsql SET search_path=public AS $$ BEGIN
 IF length(trim(NEW.title)) < 2 THEN RAISE EXCEPTION 'Informe o nome da recompensa'; END IF;
 IF NEW.active AND (NOT NEW.authorized_operation OR length(trim(NEW.conditions)) < 3) THEN RAISE EXCEPTION 'Ativação exige operação autorizada e condições de utilização'; END IF;
 NEW.updated_at=now(); RETURN NEW; END $$;
CREATE TRIGGER validate_reward BEFORE INSERT OR UPDATE ON public.rewards FOR EACH ROW EXECUTE FUNCTION public.validate_reward();
CREATE TRIGGER audit_rewards AFTER INSERT OR UPDATE ON public.rewards FOR EACH ROW EXECUTE FUNCTION public.log_activity();
INSERT INTO public.rewards(category_id,title,cost_points,discount_brl,conditions) VALUES
('supermercado','Desconto de R$ 5 no supermercado',200,5,'Proposta desativada. Depende de parceria ou operação autorizada.'),
('supermercado','Desconto de R$ 10 no supermercado',350,10,'Proposta desativada. Depende de parceria ou operação autorizada.'),
('supermercado','Desconto de R$ 15 no supermercado',500,15,'Proposta desativada. Depende de parceria ou operação autorizada.'),
('supermercado','Desconto de R$ 20 no supermercado',650,20,'Proposta desativada. Depende de parceria ou operação autorizada.'),
('transporte','Crédito de 1 passagem de ônibus',300,NULL,'Proposta desativada. Não há integração com operadoras de transporte.'),
('transporte','Crédito de 1 passagem de metrô',300,NULL,'Proposta desativada. Não há integração com operadoras de transporte.'),
('transporte','Crédito de 1 passagem de trem',300,NULL,'Proposta desativada. Não há integração com operadoras de transporte.'),
('transporte','Pacote de 5 passagens',1300,NULL,'Proposta desativada. Não há integração com operadoras de transporte.'),
('faculdade','Desconto de R$ 5 em itens da faculdade',250,5,'Proposta desativada. Depende de operação autorizada pela instituição.'),
('faculdade','Desconto de R$ 10 em itens da faculdade',450,10,'Proposta desativada. Depende de operação autorizada pela instituição.'),
('faculdade','Desconto de R$ 15 em itens da faculdade',600,15,'Proposta desativada. Depende de operação autorizada pela instituição.'),
('faculdade','Desconto de R$ 20 em itens da faculdade',800,20,'Proposta desativada. Depende de operação autorizada pela instituição.');

CREATE TABLE public.reward_redemptions (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), citizen_id uuid NOT NULL REFERENCES public.citizens(id), reward_id uuid NOT NULL REFERENCES public.rewards(id),
 station_id uuid REFERENCES public.stations(id), operator_id uuid NOT NULL, request_id uuid NOT NULL UNIQUE,
 reward_title text NOT NULL, category_id text NOT NULL, conditions text NOT NULL, discount_brl numeric,
 points integer NOT NULL CHECK(points>=200), code text NOT NULL UNIQUE DEFAULT upper(replace(gen_random_uuid()::text,'-','')),
 status text NOT NULL DEFAULT 'disponivel' CHECK(status IN ('pendente','disponivel','utilizado','cancelado','expirado')),
 expires_at timestamptz, used_at timestamptz, cancelled_at timestamptz, created_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT ON public.reward_redemptions TO authenticated;
GRANT ALL ON public.reward_redemptions TO service_role;
ALTER TABLE public.reward_redemptions ENABLE ROW LEVEL SECURITY;
CREATE POLICY "staff read redemptions" ON public.reward_redemptions FOR SELECT TO authenticated USING(public.is_staff(auth.uid()));
CREATE INDEX reward_redemptions_citizen ON public.reward_redemptions(citizen_id,created_at DESC);
CREATE INDEX reward_redemptions_date ON public.reward_redemptions(created_at);
CREATE TABLE public.reward_events (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), redemption_id uuid NOT NULL REFERENCES public.reward_redemptions(id),
 action text NOT NULL CHECK(action IN ('resgate','utilizacao','cancelamento')), actor_id uuid NOT NULL, created_at timestamptz NOT NULL DEFAULT now(),
 UNIQUE(redemption_id,action)
);
GRANT SELECT ON public.reward_events TO authenticated;
GRANT ALL ON public.reward_events TO service_role;
ALTER TABLE public.reward_events ENABLE ROW LEVEL SECURITY;
CREATE POLICY "admin read reward events" ON public.reward_events FOR SELECT TO authenticated USING(public.has_role(auth.uid(),'admin'));
CREATE TRIGGER audit_redemptions AFTER INSERT OR UPDATE ON public.reward_redemptions FOR EACH ROW EXECUTE FUNCTION public.log_activity();

CREATE VIEW public.ecopoint_movements WITH (security_invoker=true) AS
SELECT id::text AS id,citizen_id,'descarte'::text AS kind,points::bigint AS amount,created_at,material AS description FROM public.discards
UNION ALL SELECT id::text||':resgate',citizen_id,'resgate',-points::bigint,created_at,reward_title FROM public.reward_redemptions
UNION ALL SELECT id::text||':estorno',citizen_id,'estorno',points::bigint,cancelled_at,reward_title FROM public.reward_redemptions WHERE status='cancelado';
GRANT SELECT ON public.ecopoint_movements TO authenticated,service_role;
CREATE VIEW public.ecopoint_wallets WITH (security_invoker=true) AS
SELECT c.id,c.ra,c.name,c.status,coalesce((SELECT sum(amount) FROM public.ecopoint_movements m WHERE m.citizen_id=c.id),0)::bigint AS balance,
coalesce((SELECT sum(points) FROM public.discards d WHERE d.citizen_id=c.id),0)::bigint AS earned,
coalesce((SELECT sum(points) FROM public.reward_redemptions r WHERE r.citizen_id=c.id AND r.status<>'cancelado'),0)::bigint AS spent FROM public.citizens c;
GRANT SELECT ON public.ecopoint_wallets TO authenticated,service_role;
CREATE OR REPLACE VIEW public.citizen_balances WITH (security_invoker=true) AS
SELECT c.id,c.ra,c.name,c.status,c.created_at,(SELECT count(*)::integer FROM public.discards d WHERE d.citizen_id=c.id) AS discard_count,
(coalesce((SELECT sum(points) FROM public.discards d WHERE d.citizen_id=c.id),0)-coalesce((SELECT sum(points) FROM public.reward_redemptions r WHERE r.citizen_id=c.id AND r.status<>'cancelado'),0))::integer AS points FROM public.citizens c;
GRANT SELECT ON public.citizen_balances TO authenticated,service_role;

CREATE FUNCTION public.redeem_reward(_citizen_id uuid,_reward_id uuid,_request_id uuid,_station_id uuid DEFAULT NULL) RETURNS public.reward_redemptions LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE c public.citizens; r public.rewards; d public.reward_redemptions; bal bigint;
BEGIN
 IF NOT public.is_staff(auth.uid()) THEN RAISE EXCEPTION 'Somente equipe autorizada pode realizar atendimento'; END IF;
 IF _request_id IS NULL THEN RAISE EXCEPTION 'Identificador de confirmação obrigatório'; END IF;
 SELECT * INTO c FROM public.citizens WHERE id=_citizen_id FOR UPDATE;
 IF c.id IS NULL OR c.status<>'ativo' THEN RAISE EXCEPTION 'Cidadão inexistente ou bloqueado'; END IF;
 SELECT * INTO d FROM public.reward_redemptions WHERE request_id=_request_id;
 IF d.id IS NOT NULL THEN
  IF d.citizen_id<>_citizen_id OR d.reward_id<>_reward_id OR d.operator_id<>auth.uid() THEN RAISE EXCEPTION 'Confirmação já utilizada'; END IF;
  RETURN d;
 END IF;
 SELECT * INTO r FROM public.rewards WHERE id=_reward_id FOR UPDATE;
 IF r.id IS NULL OR NOT r.active OR NOT r.authorized_operation THEN RAISE EXCEPTION 'Recompensa indisponível'; END IF;
 IF r.stock<1 THEN RAISE EXCEPTION 'Recompensa sem estoque'; END IF;
 SELECT coalesce((SELECT sum(points) FROM public.discards WHERE citizen_id=c.id),0)-coalesce((SELECT sum(points) FROM public.reward_redemptions WHERE citizen_id=c.id AND status<>'cancelado'),0) INTO bal;
 IF bal<r.cost_points THEN RAISE EXCEPTION 'Saldo insuficiente'; END IF;
 INSERT INTO public.reward_redemptions(citizen_id,reward_id,station_id,operator_id,request_id,reward_title,category_id,conditions,discount_brl,points,expires_at)
 VALUES(c.id,r.id,_station_id,auth.uid(),_request_id,r.title,r.category_id,r.conditions,r.discount_brl,r.cost_points,CASE WHEN r.validity_days IS NOT NULL THEN now()+r.validity_days*interval '1 day' END) RETURNING * INTO d;
 UPDATE public.rewards SET stock=stock-1 WHERE id=r.id;
 INSERT INTO public.reward_events(redemption_id,action,actor_id) VALUES(d.id,'resgate',auth.uid());
 RETURN d;
END $$;
REVOKE ALL ON FUNCTION public.redeem_reward(uuid,uuid,uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.redeem_reward(uuid,uuid,uuid,uuid) TO authenticated,service_role;

CREATE FUNCTION public.manage_redemption(_code text,_action text) RETURNS public.reward_redemptions LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE d public.reward_redemptions; cid uuid;
BEGIN
 IF NOT public.has_role(auth.uid(),'admin') THEN RAISE EXCEPTION 'Somente administradores podem validar ou cancelar cupons'; END IF;
 IF _action NOT IN ('utilizar','cancelar') OR _action IS NULL THEN RAISE EXCEPTION 'Ação inválida'; END IF;
 SELECT citizen_id INTO cid FROM public.reward_redemptions WHERE code=upper(trim(_code));
 IF cid IS NULL THEN RAISE EXCEPTION 'Cupom não encontrado'; END IF;
 PERFORM 1 FROM public.citizens WHERE id=cid FOR UPDATE;
 SELECT * INTO d FROM public.reward_redemptions WHERE code=upper(trim(_code)) FOR UPDATE;
 IF _action='cancelar' THEN
  IF d.status='cancelado' THEN RETURN d; END IF;
  IF d.status='utilizado' THEN RAISE EXCEPTION 'Cupom utilizado não pode ser cancelado'; END IF;
  UPDATE public.reward_redemptions SET status='cancelado',cancelled_at=now() WHERE id=d.id RETURNING * INTO d;
  UPDATE public.rewards SET stock=stock+1 WHERE id=d.reward_id;
  INSERT INTO public.reward_events(redemption_id,action,actor_id) VALUES(d.id,'cancelamento',auth.uid());
 ELSE
  IF d.status<>'disponivel' THEN RAISE EXCEPTION 'Cupom indisponível ou já utilizado'; END IF;
  IF d.expires_at IS NOT NULL AND d.expires_at<=now() THEN RAISE EXCEPTION 'Cupom expirado'; END IF;
  UPDATE public.reward_redemptions SET status='utilizado',used_at=now() WHERE id=d.id RETURNING * INTO d;
  INSERT INTO public.reward_events(redemption_id,action,actor_id) VALUES(d.id,'utilizacao',auth.uid());
 END IF;
 RETURN d;
END $$;
REVOKE ALL ON FUNCTION public.manage_redemption(text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.manage_redemption(text,text) TO authenticated,service_role;

ALTER TABLE public.discards ADD COLUMN confirmation_id uuid;
CREATE UNIQUE INDEX discards_confirmation_id ON public.discards(confirmation_id) WHERE confirmation_id IS NOT NULL;
CREATE FUNCTION public.confirm_discard(_citizen_id uuid,_station_id uuid,_category text,_material text,_confidence numeric,_confirmation_id uuid) RETURNS public.discards LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE d public.discards;
BEGIN
 IF NOT public.is_staff(auth.uid()) THEN RAISE EXCEPTION 'Sem permissão para registrar descartes'; END IF;
 IF _confirmation_id IS NULL THEN RAISE EXCEPTION 'Identificador de confirmação obrigatório'; END IF;
 PERFORM 1 FROM public.citizens WHERE id=_citizen_id FOR UPDATE;
 SELECT * INTO d FROM public.discards WHERE confirmation_id=_confirmation_id;
 IF d.id IS NOT NULL THEN
  IF d.citizen_id<>_citizen_id OR d.operator_id<>auth.uid() OR d.category<>_category THEN RAISE EXCEPTION 'Confirmação já utilizada'; END IF;
  RETURN d;
 END IF;
 IF _station_id IS NULL OR NOT EXISTS(SELECT 1 FROM public.stations WHERE id=_station_id AND status='ativa') THEN RAISE EXCEPTION 'Selecione uma estação ativa'; END IF;
 IF _confidence IS NULL OR _confidence<0 OR _confidence>1 OR length(trim(coalesce(_material,'')))<1 THEN RAISE EXCEPTION 'Classificação inválida'; END IF;
 d=public.confirm_discard(_citizen_id,_station_id,_category,_material,_confidence);
 UPDATE public.discards SET confirmation_id=_confirmation_id WHERE id=d.id RETURNING * INTO d;
 RETURN d;
END $$;
REVOKE ALL ON FUNCTION public.confirm_discard(uuid,uuid,text,text,numeric,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.confirm_discard(uuid,uuid,text,text,numeric,uuid) TO authenticated,service_role;

CREATE FUNCTION public.rewards_dashboard(_start timestamptz,_end timestamptz,_station_id uuid DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=public AS $$
DECLARE result jsonb;
BEGIN
 IF NOT public.is_staff(auth.uid()) THEN RAISE EXCEPTION 'Sem permissão para indicadores'; END IF;
 IF _start IS NULL OR _end IS NULL OR _start>=_end THEN RAISE EXCEPTION 'Período inválido'; END IF;
 WITH ds AS (SELECT * FROM public.discards WHERE created_at>=_start AND created_at<_end AND (_station_id IS NULL OR station_id=_station_id)),
 rs AS (SELECT * FROM public.reward_redemptions WHERE created_at>=_start AND created_at<_end AND (_station_id IS NULL OR station_id=_station_id)),
 participants AS (SELECT citizen_id FROM ds UNION SELECT citizen_id FROM rs),
 cats AS (SELECT category_id,count(*) AS count,sum(points) AS points FROM rs WHERE status<>'cancelado' GROUP BY category_id),
 popular AS (SELECT reward_title AS title,count(*) AS count FROM rs WHERE status<>'cancelado' GROUP BY reward_title ORDER BY count(*) DESC LIMIT 10),
 daily AS (SELECT to_char(created_at AT TIME ZONE 'America/Sao_Paulo','YYYY-MM-DD') AS day,sum(points) AS points,count(*) AS count FROM rs WHERE status<>'cancelado' GROUP BY day ORDER BY day)
 SELECT jsonb_build_object('distributed',coalesce((SELECT sum(points) FROM ds),0),
 'redeemed',coalesce((SELECT sum(points) FROM rs WHERE status<>'cancelado'),0),
 'circulation',coalesce((SELECT sum(points) FROM public.discards),0)-coalesce((SELECT sum(points) FROM public.reward_redemptions WHERE status<>'cancelado'),0),
 'redemptions',(SELECT count(*) FROM rs),'participants',(SELECT count(*) FROM participants),
 'average',coalesce((SELECT sum(points)::numeric FROM ds)/nullif((SELECT count(DISTINCT citizen_id) FROM ds),0),0),
 'categories',coalesce((SELECT jsonb_agg(cats) FROM cats),'[]'::jsonb),
 'popular',coalesce((SELECT jsonb_agg(popular) FROM popular),'[]'::jsonb),
 'daily',coalesce((SELECT jsonb_agg(daily) FROM daily),'[]'::jsonb)) INTO result;
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION public.rewards_dashboard(timestamptz,timestamptz,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.rewards_dashboard(timestamptz,timestamptz,uuid) TO authenticated,service_role;