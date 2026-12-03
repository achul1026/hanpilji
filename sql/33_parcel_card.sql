-- ── 필지 카드: 필지번호(PNU) 하나로 토지 한 줄(지목 · 면적 · 개별공시지가 · 용도지역 · 토지거래허가) ──
-- 부동산 AI 서비스의 상가 · 사무실 · 단독 · 토지 매물용(단지가 아니라 q_property_card가 0줄인 필지). 2026-12-03 요청 2.1
-- 값마다 가진 것 중 정확한 것을 먼저 씀. 없으면 비우고 missing에 적음(행은 그래도 돌려줌)
--   지목    : 토지대장(V-World 토지특성, dim_parcel.land_category) → 없으면 연속지적도 지목 부호(geo_parcel.jimok)를 이름으로
--   면적    : 토지대장 면적 → 없으면 지적도 도면 면적(참고값). area_kind에 어느 쪽인지 적음
--   공시지가: 개별공시지가 최신 해(서울시 파일 · V-World). price_yoy_pct는 바로 앞 해 값이 있을 때만
--   용도지역: V-World 토지이용계획(포함 · 저촉만, 접함 제외) → 없으면 건축물대장 지역지구 → 없으면 토지특성의 용도지역 1 · 2
--   토지거래허가: core.ref_permit_zone은 지금 아파트 대상 지정만 담음. 그래서 이 필지가 아파트 단지 필지일 때만 채움.
--                 압구정 · 여의도 · 목동 · 성수처럼 아파트가 아닌 땅에도 걸리는 지정 구역은 여기서 알 수 없음(비어 있어도 「해당 없음」이 아님)
-- V-World 토지특성 · 토지이용계획은 지금 서울 아파트 단지 필지만 받음(scripts/batch.sh --complex-only).
-- 단지가 아닌 필지는 지목 · 용도지역이 비고 공시지가(서울시 파일, 서울 전 필지)와 지적도 값만 나올 수 있음
-- 필지가 dim_parcel · geo_parcel 어디에도 없으면 0줄. PNU 19자리가 아니면 0줄
-- 지적도(geo_parcel)를 읽으므로 PostGIS가 있는 DB에만 올림(init_db.sh --postgis)
SET search_path = public, extensions;

BEGIN;
DROP FUNCTION IF EXISTS mart.q_parcel_card(text);
CREATE FUNCTION mart.q_parcel_card(p_pnu text)
RETURNS TABLE (pnu varchar, jibun text, address text,
               jimok text, jimok_source text, area_m2 numeric, area_kind text,
               price_per_m2 bigint, price_year int, price_yoy_pct numeric, price_source text,
               zones text, zone_source text, land_use text, road_side text, terrain text,
               permit_name text, permit_from date, permit_to date, permit_rule text, permit_url text,
               complex_name text, missing text[], source text, asof date, row_total bigint)
LANGUAGE sql STABLE AS $$
    WITH k AS (
        SELECT btrim(p_pnu)::varchar AS pnu WHERE btrim(p_pnu) ~ '^[0-9]{19}$'
    ), base AS (   -- 필지 자체. 지번은 PNU에서 바로 만듦(11번째 자리 2 = 산)
        SELECT k.pnu, r.sido, r.sigungu, r.emd,
               CASE WHEN substr(k.pnu, 11, 1) = '2' THEN '산 ' ELSE '' END || substr(k.pnu, 12, 4)::int
                   || CASE WHEN substr(k.pnu, 16, 4)::int > 0 THEN '-' || substr(k.pnu, 16, 4)::int ELSE '' END AS jb,
               dp.land_category, dp.area_m2 AS dp_area, dp.source AS dp_src, dp.asof AS dp_asof,
               gp.jimok AS gp_jimok, round(ST_Area(gp.geom)::numeric, 1) AS gp_area, gp.source AS gp_src, gp.asof AS gp_asof
        FROM k LEFT JOIN core.dim_parcel dp ON dp.pnu = k.pnu
               LEFT JOIN core.geo_parcel gp ON gp.pnu = k.pnu
               LEFT JOIN core.dim_region r ON r.lawd_cd = left(k.pnu, 10)
        WHERE dp.pnu IS NOT NULL OR gp.pnu IS NOT NULL
    ), price AS (   -- 개별공시지가 최신 해(표준지 값이 같은 해에 따로 있으면 개별 값을 먼저)
        SELECT lp.price_per_m2, lp.base_year::int AS yr, lp.is_standard, lp.source, lp.asof
        FROM core.fact_land_price lp JOIN k USING (pnu)
        ORDER BY lp.base_year DESC, lp.is_standard LIMIT 1
    ), prev AS (
        SELECT lp.price_per_m2 FROM core.fact_land_price lp JOIN k USING (pnu), price
        WHERE lp.base_year = price.yr - 1 AND lp.is_standard = price.is_standard
    ), ch AS (      -- 토지특성 최신 해(이용상황 · 도로 · 지형 · 용도지역 1 · 2)
        SELECT c.* FROM core.fact_land_char c JOIN k USING (pnu) ORDER BY c.base_year DESC LIMIT 1
    ), bz AS (      -- 토지이용계획 · 건축물대장 지역지구. V-World 줄이 있으면 그것만(q_property_card와 같은 규칙)
        SELECT b.zone_cd, b.source, b.asof FROM core.bridge_parcel_zone b JOIN k USING (pnu)
        WHERE b.overlap <> '접함'
          AND (b.source = 'V-World 토지이용계획' OR NOT EXISTS (
                   SELECT 1 FROM core.bridge_parcel_zone v WHERE v.pnu = b.pnu AND v.source = 'V-World 토지이용계획'
                                                             AND v.overlap <> '접함'))
    ), zone AS (
        SELECT string_agg(DISTINCT z.zone_name, ' · ' ORDER BY z.zone_name) AS zones,
               string_agg(DISTINCT bz.source, ' · ') AS src, max(bz.asof) AS asof
        FROM bz JOIN core.dim_zone z USING (zone_cd)
        HAVING count(*) > 0
    ), zone_ch AS ( -- 위 두 가지가 없을 때: 토지특성의 용도지역 1 · 2
        SELECT string_agg(DISTINCT z.zone_name, ' · ' ORDER BY z.zone_name) AS zones, max(ch.source) AS src, max(ch.asof) AS asof
        FROM ch JOIN core.dim_zone z ON z.zone_cd IN (ch.zone_cd1, ch.zone_cd2)
        HAVING count(*) > 0
    ), cx AS (      -- 이 필지가 걸린 단지(있으면 q_property_card로 더 볼 수 있음)
        SELECT x.complex_id, x.name, x.kind FROM core.v_complex_parcel v JOIN k USING (pnu)
        JOIN core.dim_complex x USING (complex_id)
        ORDER BY (x.pnu = k.pnu) DESC, x.name LIMIT 1
    ), permit AS (  -- 오늘 효력이 있는 토지거래허가구역. 단지 종류가 지정 대상(지금은 아파트)과 같을 때만
        SELECT (array_agg(z.name ORDER BY z.start_date))[1]
                   || CASE WHEN count(*) > 1 THEN format(' 외 %s건', count(*) - 1) ELSE '' END AS name,
               min(z.start_date) AS d_from, max(z.end_date) AS d_to, (array_agg(z.rule ORDER BY z.start_date))[1] AS rule,
               (array_agg(z.source_url ORDER BY z.start_date))[1] AS url,
               string_agg(DISTINCT z.source, ' · ') AS src, max(z.asof) AS asof
        FROM base, cx JOIN core.ref_permit_zone z ON z.target = cx.kind
        WHERE left(base.pnu, 5) = ANY (z.sigungu) AND (z.emd IS NULL OR base.emd = ANY (z.emd))
          AND current_date BETWEEN z.start_date AND z.end_date
        HAVING count(*) > 0
    ), jm(code, name) AS (VALUES   -- 지적법 지목 부호(연속지적도 jibun 끝 글자) → 이름
        ('전', '전'), ('답', '답'), ('과', '과수원'), ('목', '목장용지'), ('임', '임야'), ('광', '광천지'), ('염', '염전'),
        ('대', '대'), ('장', '공장용지'), ('학', '학교용지'), ('차', '주차장'), ('주', '주유소용지'), ('창', '창고용지'),
        ('도', '도로'), ('철', '철도용지'), ('제', '제방'), ('천', '하천'), ('구', '구거'), ('유', '유지'), ('양', '양어장'),
        ('수', '수도용지'), ('공', '공원'), ('체', '체육용지'), ('원', '유원지'), ('종', '종교용지'), ('사', '사적지'),
        ('묘', '묘지'), ('잡', '잡종지'))
    SELECT base.pnu,
           concat_ws(' ', base.emd, base.jb),
           concat_ws(' ', base.sido, base.sigungu, base.emd, base.jb),
           coalesce(base.land_category, (SELECT jm.name FROM jm WHERE jm.code = base.gp_jimok)),
           CASE WHEN base.land_category IS NOT NULL THEN '토지대장(' || base.dp_src || ')'
                WHEN base.gp_jimok IS NOT NULL THEN '연속지적도 지목(참고)' END,
           coalesce(base.dp_area, base.gp_area),
           CASE WHEN base.dp_area IS NOT NULL THEN '토지대장 면적'
                WHEN base.gp_area IS NOT NULL THEN '지적도 도면 면적(참고값, 토지대장과 다를 수 있음)' END,
           price.price_per_m2, price.yr,
           CASE WHEN prev.price_per_m2 > 0 THEN round((price.price_per_m2::numeric / prev.price_per_m2 - 1) * 100, 1) END,
           CASE WHEN price.yr IS NOT NULL THEN
               CASE WHEN price.is_standard THEN '표준지공시지가' ELSE '개별공시지가' END
               || '(' || price.yr || '년 1월 1일 기준, ' || price.source || ')' END,
           coalesce(zone.zones, zone_ch.zones), coalesce(zone.src, zone_ch.src),
           ch.land_use, ch.road_side, nullif(concat_ws(' · ', ch.terrain_height, ch.terrain_shape), ''),
           permit.name, permit.d_from, permit.d_to, permit.rule, permit.url,
           cx.name,
           array_remove(ARRAY[
               CASE WHEN base.land_category IS NULL AND base.gp_jimok IS NULL THEN '지목' END,
               CASE WHEN base.dp_area IS NULL AND base.gp_area IS NULL THEN '토지 면적' END,
               CASE WHEN price.yr IS NULL THEN '공시지가' END,
               CASE WHEN coalesce(zone.zones, zone_ch.zones) IS NULL THEN '용도지역' END,
               CASE WHEN ch.pnu IS NULL THEN '토지특성(이용상황 · 도로 · 지형)' END], NULL),
           nullif(concat_ws(' · ',
               CASE WHEN base.land_category IS NOT NULL OR base.dp_area IS NOT NULL THEN base.dp_src END,
               CASE WHEN base.gp_jimok IS NOT NULL OR base.gp_area IS NOT NULL THEN base.gp_src END,
               price.source, coalesce(zone.src, zone_ch.src), ch.source, permit.src), ''),
           greatest(CASE WHEN base.land_category IS NOT NULL OR base.dp_area IS NOT NULL THEN base.dp_asof END,
                    base.gp_asof, price.asof, zone.asof, zone_ch.asof, ch.asof, permit.asof),
           count(*) OVER ()   -- 다른 mart 함수처럼 전체 건수. 필지 하나라 늘 1
    FROM base LEFT JOIN price ON true LEFT JOIN prev ON true LEFT JOIN ch ON true
         LEFT JOIN zone ON true LEFT JOIN zone_ch ON true LEFT JOIN cx ON true LEFT JOIN permit ON true
$$;
ALTER FUNCTION mart.q_parcel_card(text) SECURITY DEFINER;
ALTER FUNCTION mart.q_parcel_card(text) SET search_path = pg_catalog, public, extensions;
REVOKE EXECUTE ON FUNCTION mart.q_parcel_card(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION mart.q_parcel_card(text) TO hanpilji_gpt;
COMMIT;
