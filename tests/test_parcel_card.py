"""필지 카드(mart.q_parcel_card) 시험(2026-12-03, 부동산 AI 서비스 요청 2.1).
DB 시험은 HANPILJI_TEST_DSN(PostGIS · 15_geo.sql · 33_parcel_card.sql이 올라간 DB)이 있을 때만 돎.
시험용 구(99961)에만 쓰고 끝나면 지움.
  A 9996110300-1-0527-0000: 토지대장(V-World) 지목 · 면적, 공시지가 2년, 토지이용계획, 아파트 단지 필지(토허)
  B 9996110300-2-0012-0003: 지적도만(지목 부호 「임」, 도면 면적), 공시지가 1년, 용도지역 없음
"""
import datetime
import os
import unittest

DSN = os.environ.get("HANPILJI_TEST_DSN")
A = "9996110300105270000"
B = "9996110300200120003"


@unittest.skipUnless(DSN, "HANPILJI_TEST_DSN 없음")
class ParcelCard(unittest.TestCase):
    SGG = "99961"

    @classmethod
    def setUpClass(cls):
        import psycopg
        cls.psycopg = psycopg
        cls.cleanup()
        t = datetime.date.today()
        with psycopg.connect(DSN) as c:
            c.execute("INSERT INTO core.dim_region (lawd_cd, sido, sigungu, emd, source, asof) "
                      "VALUES ('9996110300', '시험시', '필지구', '도곡동', 't-pcd', %s)", (t,))
            c.execute("INSERT INTO core.dim_parcel (pnu, lawd_cd, jibun, ledger_type, land_category, area_m2, source, asof) "
                      "VALUES (%s, '9996110300', '527', '토지', '대', 1234.5, 'V-World 토지특성', %s), "
                      "(%s, '9996110300', '산 12-3', '임야', NULL, NULL, 't-pcd 공시지가', %s)", (A, t, B, t))
            # 100m x 50m 네모(5,000㎡). B는 지적도에만 지목 · 도형이 있음
            c.execute("INSERT INTO core.geo_parcel (pnu, jibun, jimok, geom, source, asof) VALUES "
                      "(%s, '527', '대', ST_Multi(ST_MakeEnvelope(200000, 550000, 200030, 550030, 5186)), 't-pcd 지적도', %s), "
                      "(%s, '산12-3', '임', ST_Multi(ST_MakeEnvelope(200100, 550000, 200200, 550050, 5186)), 't-pcd 지적도', %s)",
                      (A, t, B, t))
            c.execute("INSERT INTO core.fact_land_price (pnu, base_year, is_standard, price_per_m2, source, asof) VALUES "
                      "(%s, 2025, false, 10000000, 't-pcd 공시지가', %s), (%s, 2026, false, 11000000, 't-pcd 공시지가', %s), "
                      "(%s, 2026, false, 500000, 't-pcd 공시지가', %s)", (A, t, A, t, B, t))
            c.execute("INSERT INTO core.dim_zone (zone_cd, code_system, zone_name, source, asof) VALUES "
                      "('T-PCD1', 'vworld_lup', '제3종일반주거지역', 't-pcd', %s), "
                      "('T-PCD2', 'vworld_lup', '지구단위계획구역', 't-pcd', %s), "
                      "('T-PCD3', 'vworld_lup', '접한도로', 't-pcd', %s), "
                      "('T-PCD4', 'vworld_lup', '일반주거지역', 't-pcd', %s)", (t, t, t, t))
            c.execute("INSERT INTO core.bridge_parcel_zone (pnu, zone_cd, overlap, source, asof) VALUES "
                      "(%s, 'T-PCD1', '포함', 'V-World 토지이용계획', %s), (%s, 'T-PCD2', '저촉', 'V-World 토지이용계획', %s), "
                      "(%s, 'T-PCD3', '접함', 'V-World 토지이용계획', %s), (%s, 'T-PCD4', '포함', '건축물대장', %s)",
                      (A, t, A, t, A, t, A, t))
            c.execute("INSERT INTO core.fact_land_char (pnu, base_year, land_use, terrain_height, terrain_shape, road_side, "
                      "source, asof) VALUES (%s, 2026, '아파트', '평지', '세로장방', '광대소각', 'V-World 토지특성', %s)", (A, t))
            c.execute("INSERT INTO core.dim_complex (complex_id, name, lawd_cd, jibun, pnu, kind, source, asof) "
                      "VALUES ('t-pcd1', '시험렉슬', '9996110300', '527', %s, '아파트', 't-pcd', %s)", (A, t))
            c.execute("INSERT INTO core.ref_permit_zone (zone_id, name, sigungu, target, start_date, end_date, rule, law_name, "
                      "article_no, source, source_url, asof) VALUES "
                      "('t-pcd-now', '시험 토허', %s, '아파트', %s, %s, '허가 후 2년 실거주', '법', '제10조', 't-pcd 출처', 'https://x', %s)",
                      ([cls.SGG], t - datetime.timedelta(days=10), t + datetime.timedelta(days=30), t))

    @classmethod
    def tearDownClass(cls):
        cls.cleanup()

    @classmethod
    def cleanup(cls):
        with cls.psycopg.connect(DSN) as c:
            c.execute("DELETE FROM core.ref_permit_zone WHERE zone_id LIKE 't-pcd-%'")
            c.execute("DELETE FROM core.dim_complex WHERE source = 't-pcd'")
            for tbl in ("fact_land_char", "bridge_parcel_zone", "fact_land_price", "geo_parcel", "dim_parcel"):
                c.execute(f"DELETE FROM core.{tbl} WHERE pnu IN (%s, %s)", (A, B))
            c.execute("DELETE FROM core.dim_zone WHERE zone_cd LIKE 'T-PCD%'")
            c.execute("DELETE FROM core.dim_region WHERE source = 't-pcd'")

    def card(self, pnu):
        with self.psycopg.connect(DSN) as c:
            cur = c.execute("SELECT * FROM mart.q_parcel_card(%s)", (pnu,))
            rows = cur.fetchall()
            return [dict(zip([d.name for d in cur.description], r)) for r in rows]

    def test_full_parcel(self):
        (r,) = self.card(A)
        self.assertEqual(r["jibun"], "도곡동 527")
        self.assertEqual(r["address"], "시험시 필지구 도곡동 527")
        self.assertEqual((r["jimok"], float(r["area_m2"]), r["area_kind"]), ("대", 1234.5, "토지대장 면적"))
        self.assertEqual((r["price_per_m2"], r["price_year"], float(r["price_yoy_pct"])), (11_000_000, 2026, 10.0))
        self.assertEqual(r["zones"], "제3종일반주거지역 · 지구단위계획구역",
                         "V-World 줄이 있으면 건축물대장 「일반주거지역」은 빼고, 접함도 뺌")
        self.assertEqual((r["land_use"], r["road_side"], r["terrain"]), ("아파트", "광대소각", "평지 · 세로장방"))
        self.assertEqual((r["permit_name"], r["permit_rule"], r["permit_url"]), ("시험 토허", "허가 후 2년 실거주", "https://x"))
        self.assertEqual(r["complex_name"], "시험렉슬")
        self.assertEqual(r["missing"], [])
        self.assertIn("V-World 토지특성", r["source"])
        self.assertEqual(r["asof"], datetime.date.today())
        self.assertEqual(r["row_total"], 1)

    def test_map_only_parcel(self):
        (r,) = self.card(B)
        self.assertEqual(r["jibun"], "도곡동 산 12-3")
        self.assertEqual((r["jimok"], r["jimok_source"]), ("임야", "연속지적도 지목(참고)"), "지목 부호를 이름으로")
        self.assertEqual(float(r["area_m2"]), 5000.0)
        self.assertIn("도면 면적", r["area_kind"])
        self.assertEqual((r["price_per_m2"], r["price_yoy_pct"]), (500_000, None), "앞 해 값이 없으면 변동률은 비움")
        self.assertIsNone(r["permit_name"], "단지가 아니면 아파트 대상 토허를 붙이지 않음")
        self.assertIsNone(r["complex_name"])
        self.assertEqual(r["missing"], ["용도지역", "토지특성(이용상황 · 도로 · 지형)"])

    def test_unknown_or_bad_pnu(self):
        self.assertEqual(self.card("9996110300199990000"), [], "어디에도 없는 필지는 0줄")
        self.assertEqual(self.card("도곡동 527"), [], "PNU 19자리가 아니면 0줄")
        self.assertEqual(len(self.card(f" {A} ")), 1, "앞뒤 빈칸은 무시")


if __name__ == "__main__":
    unittest.main()
