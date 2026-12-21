-- ============================================================================
--  InVibe Travel Manager · schema.sql
--  DDL relazionale (PostgreSQL) derivato 1:1 dalle entità reali del backend
--  invibeData: Practices, Participants, Services, Installments, Payments, Utente.
--
--  Mapping: il backend Base44 memorizza le entità come documenti JSON-schema
--  con id testuali. Questo file è la traduzione relazionale equivalente, con
--  gli stessi campi, le stesse regole di calcolo e gli stessi vincoli che il
--  codice di invibeData applica a runtime.
--
--  Regole di calcolo riprodotte dal backend:
--   · total_quota            = SOMMA(services.amount_eur) del partecipante
--   · rata 1 e 2             = ROUND(total_quota * percent / 100, 2)
--   · rata 3                 = total_quota - rata1 - rata2  (differenza esatta)
--   · paid/remaining rata    = incassato e residuo della singola rata
--   · paid/remaining parte.  = SOMMA delle rate del partecipante
--   · bonifico               = imputato alle rate con residuo > 0 per scadenza
-- ============================================================================

BEGIN;

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ----------------------------------------------------------------------------
-- Utente (entità base Base44 "User"): operatore back-office InVibe o viaggiatore
-- ----------------------------------------------------------------------------
CREATE TABLE users (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  email         TEXT NOT NULL UNIQUE,
  full_name     TEXT NOT NULL DEFAULT '',
  role          TEXT NOT NULL DEFAULT 'user' CHECK (role IN ('admin', 'user')),
  created_date  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_date  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------------------
-- Practices: la pratica/viaggio. Un solo IBAN virtuale condiviso dai partecipanti
-- ----------------------------------------------------------------------------
CREATE TABLE practices (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  practice_id   TEXT NOT NULL UNIQUE,                 -- es. CASE-1001
  virtual_iban  TEXT NOT NULL UNIQUE,                 -- es. DEMO-IBAN-1001
  destination   TEXT NOT NULL DEFAULT '',             -- es. Zante
  start_date    DATE,                                 -- turno: inizio
  end_date      DATE,                                 -- turno: fine
  created_date  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_date  TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by_id UUID REFERENCES users(id) ON DELETE SET NULL,
  CONSTRAINT practices_turn_chk
    CHECK (start_date IS NULL OR end_date IS NULL OR end_date >= start_date)
);

-- ----------------------------------------------------------------------------
-- Participants: 1:N con Practices. Aggrega quota, incassato e residuo
-- ----------------------------------------------------------------------------
CREATE TABLE participants (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  external_id      TEXT NOT NULL,                     -- es. P-001
  practice_id      TEXT NOT NULL
                     REFERENCES practices(practice_id) ON UPDATE CASCADE ON DELETE CASCADE,
  first_name       TEXT NOT NULL DEFAULT '',
  last_name        TEXT NOT NULL DEFAULT '',
  full_name        TEXT NOT NULL,                     -- es. "Mario Rossi"
  total_quota      NUMERIC(10,2) NOT NULL DEFAULT 0,  -- somma dei servizi
  paid_amount      NUMERIC(10,2) NOT NULL DEFAULT 0,  -- somma incassato rate
  remaining_amount NUMERIC(10,2) NOT NULL DEFAULT 0,  -- somma residuo rate
  created_date     TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_date     TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by_id    UUID REFERENCES users(id) ON DELETE SET NULL,
  CONSTRAINT participants_ext_uniq UNIQUE (practice_id, external_id),
  CONSTRAINT participants_quota_chk      CHECK (total_quota      >= 0),
  CONSTRAINT participants_paid_chk       CHECK (paid_amount      >= 0),
  CONSTRAINT participants_remaining_chk  CHECK (remaining_amount >= 0),
  -- coerenza dei totali (tolleranza di 1 centesimo per gli arrotondamenti)
  CONSTRAINT participants_balance_chk CHECK (
    remaining_amount BETWEEN (total_quota - paid_amount) - 0.01
                        AND (total_quota - paid_amount) + 0.01
  )
);

CREATE INDEX idx_participants_practice ON participants(practice_id);

-- ----------------------------------------------------------------------------
-- Services: singola voce acquistata, concorre alla quota individuale
-- ----------------------------------------------------------------------------
CREATE TABLE services (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  participant_id UUID NOT NULL REFERENCES participants(id) ON DELETE CASCADE,
  code           TEXT NOT NULL,                        -- es. PACKAGE, NAVETTA
  name           TEXT NOT NULL DEFAULT '',             -- es. Pacchetto viaggio
  amount_eur     NUMERIC(10,2) NOT NULL DEFAULT 0,
  created_date   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_date   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT services_amount_chk CHECK (amount_eur >= 0)
);

CREATE INDEX idx_services_participant ON services(participant_id);

-- ----------------------------------------------------------------------------
-- Installments: le 3 rate 40/30/30 di ogni partecipante
-- ----------------------------------------------------------------------------
CREATE TABLE installments (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  participant_id   UUID NOT NULL REFERENCES participants(id) ON DELETE CASCADE,
  number           SMALLINT NOT NULL CHECK (number BETWEEN 1 AND 3),
  percent          NUMERIC(5,2) NOT NULL CHECK (percent > 0 AND percent <= 100),
  due_date         DATE,
  amount           NUMERIC(10,2) NOT NULL DEFAULT 0,
  paid_amount      NUMERIC(10,2) NOT NULL DEFAULT 0,
  remaining_amount NUMERIC(10,2) NOT NULL DEFAULT 0,
  created_date     TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_date     TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT installments_uniq UNIQUE (participant_id, number),
  CONSTRAINT installments_amount_chk    CHECK (amount           >= 0),
  CONSTRAINT installments_paid_chk      CHECK (paid_amount      >= 0),
  CONSTRAINT installments_remaining_chk CHECK (remaining_amount >= 0),
  -- mai incassare più del dovuto (tolleranza di 1 centesimo)
  CONSTRAINT installments_overpaid_chk  CHECK (paid_amount <= amount + 0.01),
  -- residuo coerente con dovuto e incassato
  CONSTRAINT installments_balance_chk CHECK (
    remaining_amount BETWEEN (amount - paid_amount) - 0.01
                        AND (amount - paid_amount) + 0.01
  )
);

CREATE INDEX idx_installments_participant ON installments(participant_id, number);
CREATE INDEX idx_installments_due ON installments(due_date);

-- ----------------------------------------------------------------------------
-- Payments: movimento bancario (CSV) attribuito tramite IBAN virtuale + causale
-- ----------------------------------------------------------------------------
CREATE TABLE payments (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  id_movimento   TEXT NOT NULL UNIQUE,                 -- es. TX-001 (anti-duplicato)
  data           DATE,
  iban_virtuale  TEXT NOT NULL
                   REFERENCES practices(virtual_iban) ON UPDATE CASCADE,
  importo        NUMERIC(10,2) NOT NULL CHECK (importo > 0),
  causale        TEXT NOT NULL DEFAULT '',             -- es. "CASE-1001 Mario Rossi"
  practice_id    TEXT
                   REFERENCES practices(practice_id) ON UPDATE CASCADE,
  -- NULL = movimento in attesa di riconciliazione manuale
  participant_id UUID REFERENCES participants(id) ON DELETE SET NULL,
  created_date   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_date   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT payments_iban_upper_chk CHECK (iban_virtuale = UPPER(iban_virtuale))
);

CREATE INDEX idx_payments_practice ON payments(practice_id);
CREATE INDEX idx_payments_participant ON payments(participant_id);
CREATE INDEX idx_payments_data ON payments(data);

-- ----------------------------------------------------------------------------
-- updated_date automatico su tutte le tabelle
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION set_updated_date() RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_date = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['users','practices','participants','services','installments','payments']
  LOOP
    EXECUTE format('CREATE TRIGGER trg_%s_updated BEFORE UPDATE ON %I
                    FOR EACH ROW EXECUTE FUNCTION set_updated_date()', t, t);
  END LOOP;
END $$;

-- ----------------------------------------------------------------------------
-- Viste di riepilogo (rispecchiano i totali mostrati in dashboard)
-- ----------------------------------------------------------------------------
CREATE VIEW v_practice_totals AS
SELECT p.practice_id,
       p.destination,
       p.virtual_iban,
       COALESCE(SUM(pa.total_quota), 0)      AS quota_totale,
       COALESCE(SUM(pa.paid_amount), 0)      AS incassato,
       COALESCE(SUM(pa.remaining_amount), 0) AS residuo
FROM practices p
LEFT JOIN participants pa ON pa.practice_id = p.practice_id
GROUP BY p.practice_id, p.destination, p.virtual_iban;

CREATE VIEW v_installment_status AS
SELECT i.participant_id,
       i.number,
       i.due_date,
       i.amount,
       i.paid_amount,
       i.remaining_amount,
       CASE WHEN i.remaining_amount <= 0.004 THEN 'Saldata'
            WHEN i.paid_amount > 0           THEN 'Parziale'
            ELSE 'Da pagare' END             AS stato
FROM installments i;

COMMIT;
