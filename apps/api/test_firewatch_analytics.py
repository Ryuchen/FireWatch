from datetime import datetime, timedelta
from unittest import TestCase
from firewatch_analytics import analyze_intraday, limit_streak, daily_breakout, aggregate_flows


class AnalyticsTests(TestCase):
    @staticmethod
    def bars(flat=False):
        out = []
        for d in range(5):
            for h,m in [(9,30),(13,0)]:
                for i in range(1,9):
                    t = datetime(2026,11,23+d,h,m)+timedelta(minutes=i*15)
                    p = 10 if flat else 10+len(out)/10
                    out.append(dict(time=t.isoformat(),open=p,high=p+.1,low=p-.1,close=p,volume=10))
        return out

    def test_consensus_no_lunch_or_auction(self):
        a=self.bars()
        # 5 days x 4 hourly valid bars => 20, not enough for the 30-point hour mean.
        self.assertIsNone(analyze_intraday(a,"2026-11-28T08:00")['consensus'])
        b=[]
        for j,row in enumerate(a):
            r=row.copy()
            r['time']=(datetime.fromisoformat(row['time'])-timedelta(days=7)).isoformat()
            r.update({k:v-8 for k,v in row.items() if k in ('open','high','low','close')})
            b.append(r)
        z=analyze_intraday(b+a,"2026-11-28T08:00")
        self.assertTrue(z['consensus'])
        h=z['intervals']['60']
        self.assertEqual(h['complete_bars'],40)
        self.assertEqual(h['last_bar']['start'],'2026-11-27T14:00:00+08:00')
        self.assertEqual(h['last_bar']['volume'],40)

    def test_partial_missing_and_flat(self):
        a=self.bars(True)
        z=analyze_intraday(a,"2026-11-27T14:46")['intervals']
        self.assertFalse(z['15']['strict_multihead'])
        self.assertEqual(z['15']['last_bar']['time'],'2026-11-27T14:45:00+08:00')
        self.assertEqual(z['60']['last_bar']['time'],'2026-11-27T14:00:00+08:00')
        z=analyze_intraday(a[:-1],"2026-11-27T15:00")['intervals']
        self.assertEqual(z['30']['status'],'missing_latest_interval')
        self.assertIsNone(z['30']['strict_multihead'])


    def test_golden_cross_uses_only_completed_bars(self):
        a=self.bars(True)
        a[-1].update(close=11,high=11)
        before=analyze_intraday(a,"2026-11-27T14:59")['intervals']['15']
        after=analyze_intraday(a,"2026-11-27T07:00:00+00:00")['intervals']['15']
        self.assertEqual(before['golden_crosses'],[])
        self.assertEqual(len(after['golden_crosses']),6)
        self.assertTrue(after['strict_multihead'])

    def test_crossover_study_and_same_clock_volume(self):
        flat = self.bars(True)
        flat[-3].update(close=11, high=11.2)
        flat[-2].update(close=12, high=12.3)
        flat[-1].update(close=9, low=8.5)
        flat[-16].update(volume=30)
        morning = analyze_intraday(flat, "2026-11-27T09:51", study=True)["same_clock"]
        self.assertEqual(morning["time"], "2026-11-27T09:45:00+08:00")
        self.assertEqual(morning["sample_count"], 4)
        self.assertEqual(morning["relative_volume"], 3)
        opened = analyze_intraday(flat, "2026-11-27T14:59", study=True)["intervals"]["15"]["crossover_study"]
        self.assertEqual(opened["censored"][0]["reason"], "open")
        exited = analyze_intraday(flat, "2026-11-27T15:00", study=True)["intervals"]["15"]["crossover_study"]
        self.assertTrue(all(count == 1 for count in exited["crosses"].values()))
        episode = exited["episodes"][0]
        self.assertEqual((episode["bars"], episode["sessions"]), (2, 1))
        self.assertAlmostEqual(episode["close_return"], 9 / 11 - 1)
        self.assertAlmostEqual(episode["mfe"], 12.3 / 11 - 1)
        self.assertAlmostEqual(episode["mae"], 8.5 / 11 - 1)
        self.assertFalse(exited["censored"])

    def test_conflicting_duplicate(self):
        a=self.bars()
        with self.assertRaises(ValueError):
            analyze_intraday(a+[dict(a[0],close=23)],"2026-11-28T08:00")

    def test_market_limits_only_equal(self):
        a=[dict(date='2026-11-25',close=10.99,high=11.00,limit_up=11.00),
           dict(date='2026-11-26',close=12.09,limit_up=12.09),
           dict(date='2026-11-27',close=13.30,limit_up=13.30)]
        self.assertEqual(limit_streak(a)['verified_consecutive_boards'],2)
        self.assertIsNone(limit_streak(a[:-1],['2026-11-25','2026-11-26','2026-11-27'])['verified_consecutive_boards'])
        with self.assertRaises(ValueError):
            limit_streak([dict(date='2026-11-27',close=12.091,limit_up=12.09)])

    def test_breakout_no_lookahead(self):
        a=[]
        for i,p in enumerate([10,10,10,11,11.2,10.0,12]):
            a.append(dict(date=f'2026-11-{i+1:02d}',open=p,high=p+.1,low=p-.1,close=p,volume=200 if i==3 else 100))
        s=daily_breakout(a,3)
        self.assertEqual(s['history'][0]['date'],'2026-11-04')
        self.assertFalse(s['history'][0]['close_held_3d'])
        self.assertAlmostEqual(s['history'][0]['return_3d'],12/11-1)
        self.assertFalse(daily_breakout(a[:4],3)['history'])
        self.assertEqual(daily_breakout(a[:4],3)['latest']['relative_volume'],2)

    def test_cumulative_flows_and_lunch(self):
        def keys(t,p):
            return dict(time='2026-11-27T'+t,super_large=p,large=-p/2,medium=0,small=-p/2)
        a=[keys('09:15',1000),keys('09:45',8),keys('11:30',20),keys('13:15',26),keys('14:00',23),
           keys('15:00',10),keys('15:05',-999)]
        x=aggregate_flows(a,'2026-11-27T15:30')['intervals']
        self.assertEqual(len(x['15']),16)
        self.assertEqual(x['15'][0]['net']['main'],4)
        self.assertEqual(x['15'][8]['net']['main'],3)
        self.assertEqual(x['60'][2]['net']['main'],1.5)
        self.assertEqual(x['60'][3]['net']['main'],-6.5)
        self.assertIsNone(x['15'][1]['net'])
        self.assertIsNone(aggregate_flows(a,'2026-11-27T15:30',False)['intervals']['15'][0]['net'])
