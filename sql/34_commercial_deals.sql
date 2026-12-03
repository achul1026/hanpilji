-- ── 주변 상업업무용 매매: 필지번호(PNU) 하나로 같은 법정동의 상업업무용 부동산 매매 실거래 ──
-- 부동산 AI 서비스의 상가 · 사무실 · 건물 매물용(2026-12-03 요청 2.3, 반경 500m 대신 법정동 단위로 합의)
-- 국토교통부 상업업무용 매매 실거래는 지번이 「1***」처럼 가려져 오고 법정동 코드가 없어 필지 위치를 알 수 없음.
-- 그래서 반경 · 거리 대신 같은 법정동(동 이름으로 법정동 코드를 붙인 거래)만 돌려줌. 동을 못 붙인 거래(시군구 단위)는 뺌
-- 건물 유형(일반 · 집합) · 건물 주용도 · 용도지역 · 대지면적 · 가린 지번은 core에 칸이 없어 원본(stg.rtms_raw)에서 읽음
-- 지분거래는 수집 때 이미 뺐고(core.fact_deal에 없음), 해제된 거래는 여기서 뺌
-- same_zone: 그 거래의 용도지역(예: 제2종일반주거)이 이 필지의 용도지역 이름과 맞으면 true, 다르면 false,
--            이 필지의 용도지역을 모르면 비움. p_same_zone_only = true면 맞는 거래만
-- 최근 계약일 순으로 최대 p_limit줄(기본 50, 최대 200). row_total은 자르기 전 전체 건수
BEGIN;
DROP FUNCTION IF EXISTS mart.q_commercial_deals(text, int, boolean, int);
CREATE FUNCTION mart.q_commercial_deals(p_pnu text, p_months int DEFAULT 24, p_same_zone_only boolean DEFAULT false,
                                        p_limit int DEFAULT 50)
RETURNS TABLE (contract_date date, emd text, jibun_masked text, building_type text, building_use text, land_use text,
               same_zone boolean, building_area_m2 numeric, land_area_m2 numeric, floor int, build_year int,
               amount bigint, price_per_bld_m2 bigint, price_per_land_m2 bigint,
               scope text, period_from date, period_to date, source text, asof date, row_total bigint)
LANGUAGE sql STABLE AS $$
    WITH k AS (
        -- 한필지 필지 목록(core.dim_parcel)에 있는 필지만. 형식만 맞는 잘못된 번호로 그 동 거래가 나오지 않게
        SELECT p.pnu::text AS pnu FROM core.dim_parcel p WHERE p.pnu = btrim(p_pnu) AND btrim(p_pnu) ~ '^[0-9]{19}$'
    ), win AS (
        SELECT (current_date - make_interval(months => greatest(1, least(coalesce(p_months, 24), 120))))::date AS d_from,
               current_date AS d_to
    ), bz AS (   -- 이 필지의 용도지역: q_parcel_card와 같은 순서. V-World 토지이용계획이 있으면 그것만(접함 제외)
        SELECT replace(z.zone_name, ' ', '') AS name FROM core.bridge_parcel_zone b JOIN k USING (pnu)
        JOIN core.dim_zone z USING (zone_cd)
        WHERE b.overlap <> '접함'
          AND (b.source = 'V-World 토지이용계획' OR NOT EXISTS (
                   SELECT 1 FROM core.bridge_parcel_zone v WHERE v.pnu = b.pnu AND v.source = 'V-World 토지이용계획'
                                                             AND v.overlap <> '접함'))
    ), pz AS (   -- 위가 없으면 토지특성 최신 해의 용도지역 1 · 2
        SELECT name FROM bz
        UNION ALL
        SELECT replace(z.zone_name, ' ', '')
        FROM (SELECT c.zone_cd1, c.zone_cd2 FROM core.fact_land_char c JOIN k USING (pnu)
              ORDER BY c.base_year DESC LIMIT 1) c
        JOIN core.dim_zone z ON z.zone_cd IN (c.zone_cd1, c.zone_cd2)
        WHERE NOT EXISTS (SELECT 1 FROM bz)
    ), d AS (
        SELECT f.contract_date, g.emd, f.amount, f.area, f.floor, f.build_year, f.source, f.asof,
               nullif(btrim(r.row_data->>'jibun'), '') AS jibun,
               nullif(btrim(r.row_data->>'buildingType'), '') AS btype,
               nullif(btrim(r.row_data->>'buildingUse'), '') AS buse,
               nullif(btrim(r.row_data->>'landUse'), '') AS luse,
               nullif(replace(btrim(r.row_data->>'plottageAr'), ',', ''), '') AS plottage
        FROM k CROSS JOIN win
        JOIN core.fact_deal f ON f.lawd_cd = left(k.pnu, 10) AND f.deal_type = '상업업무용'
                             AND f.contract_date BETWEEN win.d_from AND win.d_to AND NOT f.is_cancelled
        LEFT JOIN core.dim_region g ON g.lawd_cd = f.lawd_cd
        LEFT JOIN stg.rtms_raw r ON r.source_id = 'dg_nrg_trade' AND r.row_key = f.deal_id
    ), x AS (
        SELECT d.*,
               CASE WHEN NOT EXISTS (SELECT 1 FROM pz) OR d.luse IS NULL THEN NULL
                    ELSE EXISTS (SELECT 1 FROM pz WHERE pz.name LIKE replace(d.luse, ' ', '') || '%') END AS same,
               CASE WHEN d.plottage ~ '^[0-9]+(\.[0-9]+)?$' AND d.plottage::numeric > 0 THEN d.plottage::numeric END AS land
        FROM d
    ), y AS (
        SELECT x.* FROM x WHERE NOT coalesce(p_same_zone_only, false) OR x.same
    )
    SELECT y.contract_date, y.emd, y.jibun, y.btype, y.buse, y.luse, y.same, y.area, y.land, y.floor, y.build_year::int,
           y.amount, (y.amount / y.area)::bigint, (y.amount / y.land)::bigint,
           '같은 법정동(' || coalesce(y.emd, left(p_pnu, 10)) || ') 거래. 지번이 가려져 와서 거리 · 반경은 알 수 없음',
           win.d_from, win.d_to, y.source, y.asof, count(*) OVER ()
    FROM y CROSS JOIN win
    ORDER BY y.contract_date DESC, y.amount DESC
    LIMIT greatest(1, least(coalesce(p_limit, 50), 200))
$$;
ALTER FUNCTION mart.q_commercial_deals(text, int, boolean, int) SECURITY DEFINER;
ALTER FUNCTION mart.q_commercial_deals(text, int, boolean, int) SET search_path = pg_catalog, public;
REVOKE EXECUTE ON FUNCTION mart.q_commercial_deals(text, int, boolean, int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION mart.q_commercial_deals(text, int, boolean, int) TO hanpilji_gpt;
COMMIT;
