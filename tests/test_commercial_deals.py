"""주변 상업업무용 매매(mart.q_commercial_deals) 시험(2026-12-03, 부동산 AI 서비스 요청 2.3).
DB 시험은 HANPILJI_TEST_DSN이 있을 때만 돎. 시험용 구(99962)에만 쓰고 끝나면 지움.
대상 필지: 9996210100-1-0601-0000(역삼동 601, 용도지역 일반상업지역)
  거래 4건: 같은 동 일반상업 · 같은 동 제2종일반주거 · 같은 동 해제된 거래 · 다른 동(빠져야 함)
"""
import datetime
import json
import os
import unittest

DSN = os.environ.get("HANPILJI_TEST_DSN")
PNU = "9996210100106010000"


@unittest.skipUnless(DSN, "HANPILJI_TEST_DSN 없음")
class CommercialDeals(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        import psycopg
        cls.psycopg = psycopg
        cls.cleanup()
        t = datetime.date.today()
        ago = lambda days: t - datetime.timedelta(days=days)
        with psycopg.connect(DSN) as c:
            c.execute("INSERT INTO core.dim_region (lawd_cd, sido, sigungu, emd, source, asof) VALUES "
                      "('9996210100', '시험시', '상업구', '역삼동', 't-cd', %s), ('9996210200', '시험시', '상업구', '개포동', 't-cd', %s)",
                      (t, t))
            c.execute("INSERT INTO core.dim_parcel (pnu, lawd_cd, jibun, source, asof) VALUES (%s, '9996210100', '601', 't-cd', %s)",
                      (PNU, t))
            c.execute("INSERT INTO core.dim_zone (zone_cd, code_system, zone_name, source, asof) "
                      "VALUES ('T-CD1', 'vworld_lup', '일반상업지역', 't-cd', %s)", (t,))
            # 건축물대장은 제2종일반주거로 적혀 있어도 V-World 토지이용계획(일반상업)이 있으면 그것만 씀
            c.execute("INSERT INTO core.dim_zone (zone_cd, code_system, zone_name, source, asof) "
                      "VALUES ('T-CD2', 'vworld_lup', '제2종일반주거지역', 't-cd', %s)", (t,))
            c.execute("INSERT INTO core.bridge_parcel_zone (pnu, zone_cd, overlap, source, asof) "
                      "VALUES (%s, 'T-CD1', '포함', 'V-World 토지이용계획', %s), (%s, 'T-CD2', '포함', '건축물대장', %s)",
                      (PNU, t, PNU, t))
            run_id = c.execute("INSERT INTO ops.ingest_run (source_id) VALUES ('dg_nrg_trade') RETURNING run_id").fetchone()[0]
            cls.run_id = run_id
            deals = [  # (번호, 법정동, 며칠 전, 금액(원), 건물면적, 해제, 원본 항목)
                ("t-cd-1", "9996210100", 10, 10_000_000_000, 500.0, False,
                 {"jibun": "6**", "buildingType": "일반", "buildingUse": "업무", "landUse": "일반상업", "plottageAr": "250"}),
                ("t-cd-2", "9996210100", 40, 3_000_000_000, 300.0, False,
                 {"jibun": "7**", "buildingType": "집합", "buildingUse": "제1종근린생활", "landUse": "제2종일반주거",
                  "plottageAr": " "}),
                ("t-cd-3", "9996210100", 20, 5_000_000_000, 200.0, True,
                 {"jibun": "6**", "buildingType": "일반", "buildingUse": "판매", "landUse": "일반상업", "plottageAr": "100"}),
                ("t-cd-4", "9996210200", 5, 4_000_000_000, 400.0, False,
                 {"jibun": "1***", "buildingType": "일반", "buildingUse": "업무", "landUse": "일반상업", "plottageAr": "200"}),
            ]
            for key, lawd, days, amt, area, cancelled, raw in deals:
                c.execute("INSERT INTO core.fact_deal (deal_id, lawd_cd, deal_type, contract_date, amount, area, is_cancelled, "
                          "source, asof) VALUES (%s, %s, '상업업무용', %s, %s, %s, %s, 't-cd 실거래', %s)",
                          (key, lawd, ago(days), amt, area, cancelled, t))
                c.execute("INSERT INTO stg.rtms_raw (run_id, source_id, sigungu_cd, deal_ym, row_key, row_data) "
                          "VALUES (%s, 'dg_nrg_trade', '99962', '202612', %s, %s)", (run_id, key, json.dumps(raw)))

    @classmethod
    def tearDownClass(cls):
        cls.cleanup()

    @classmethod
    def cleanup(cls):
        with cls.psycopg.connect(DSN) as c:
            c.execute("DELETE FROM stg.rtms_raw WHERE row_key LIKE 't-cd-%'")
            c.execute("DELETE FROM ops.ingest_run WHERE run_id = %s", (getattr(cls, "run_id", -1),))
            c.execute("DELETE FROM core.fact_deal WHERE deal_id LIKE 't-cd-%'")
            c.execute("DELETE FROM core.bridge_parcel_zone WHERE pnu = %s", (PNU,))
            c.execute("DELETE FROM core.dim_zone WHERE zone_cd IN ('T-CD1', 'T-CD2')")
            c.execute("DELETE FROM core.dim_parcel WHERE pnu = %s", (PNU,))
            c.execute("DELETE FROM core.dim_region WHERE source = 't-cd'")

    def rows(self, *args):
        with self.psycopg.connect(DSN) as c:
            cur = c.execute("SELECT * FROM mart.q_commercial_deals(" + ", ".join(["%s"] * len(args)) + ")", args)
            return [dict(zip([d.name for d in cur.description], r)) for r in cur.fetchall()]

    def test_same_dong_recent_first(self):
        rows = self.rows(PNU)
        self.assertEqual([r["building_use"] for r in rows], ["업무", "제1종근린생활"], "다른 동 · 해제 거래는 빠지고 최근 순")
        a, b = rows
        self.assertEqual((a["emd"], a["jibun_masked"], a["building_type"], a["land_use"]), ("역삼동", "6**", "일반", "일반상업"))
        self.assertEqual((a["price_per_bld_m2"], a["price_per_land_m2"], float(a["land_area_m2"])), (20_000_000, 40_000_000, 250.0))
        self.assertIs(a["same_zone"], True)
        self.assertIs(b["same_zone"], False)
        self.assertIsNone(b["land_area_m2"], "집합건물은 대지면적이 빈칸으로 옴")
        self.assertIsNone(b["price_per_land_m2"])
        self.assertEqual(a["row_total"], 2)
        self.assertIn("역삼동", a["scope"])

    def test_filters(self):
        self.assertEqual([r["building_use"] for r in self.rows(PNU, 24, True)], ["업무"], "같은 용도지역만")
        self.assertEqual(len(self.rows(PNU, 1)), 1, "1개월이면 40일 전 거래는 빠짐")
        r = self.rows(PNU, 24, False, 1)
        self.assertEqual((len(r), r[0]["row_total"]), (1, 2), "자르기 전 전체 건수는 그대로")
        self.assertEqual(self.rows("역삼동 601"), [], "PNU가 아니면 0줄")
        self.assertEqual(self.rows("9996210100106020000"), [], "형식은 맞아도 필지 목록에 없는 번호면 0줄")

    def test_touching_vworld_row_does_not_hide_building_zone(self):
        """V-World 줄이 「접함」뿐이면 건축물대장 지역지구(일반상업)를 씀"""
        p2 = "9996210100106030000"
        t = datetime.date.today()
        with self.psycopg.connect(DSN) as c:
            c.execute("INSERT INTO core.dim_parcel (pnu, lawd_cd, jibun, source, asof) VALUES (%s, '9996210100', '603', 't-cd', %s)",
                      (p2, t))
            c.execute("INSERT INTO core.bridge_parcel_zone (pnu, zone_cd, overlap, source, asof) "
                      "VALUES (%s, 'T-CD2', '접함', 'V-World 토지이용계획', %s), (%s, 'T-CD1', '포함', '건축물대장', %s)",
                      (p2, t, p2, t))
        try:
            self.assertEqual([r["building_use"] for r in self.rows(p2, 24, True)], ["업무"])
        finally:
            with self.psycopg.connect(DSN) as c:
                c.execute("DELETE FROM core.bridge_parcel_zone WHERE pnu = %s", (p2,))
                c.execute("DELETE FROM core.dim_parcel WHERE pnu = %s", (p2,))


if __name__ == "__main__":
    unittest.main()
