# OrderFlow Absorption EA (MT5)

EA ที่ทำตามแนวคลิป "POV: you see everything with orderflow" คลิปนั้นใช้ footprint (bid × ask ต่อราคา), volume profile/HVN, liquidity heatmap จาก DOM, bubble ของไม้ใหญ่ และป้าย "STRONG ABSORPTION AT HVN LEVEL" / "STRONG LIQUIDITY"

ไฟล์: `OrderFlowAbsorptionEA.mq5` (MQL5, ไฟล์เดียว ไม่ต้องใช้ indicator เสริม)

## ข้อจำกัดบน XAUUSDm (Exness)

XAUUSDm เป็น CFD ไม่มีข้อมูลตลาดกลาง EA จึงใช้ตัวแทน (proxy) ตามตารางนี้

| สิ่งในคลิป | ต้องใช้ข้อมูล | XAUUSDm มีไหม | EA นี้ใช้แทนด้วย |
|---|---|---|---|
| Delta / footprint | volume จริง + ฝั่งที่เคาะ (aggressor) | ไม่มี | tick rule: ราคากลางขึ้น = ซื้อ, ลง = ขาย |
| Volume profile, POC, HVN | volume จริงต่อราคา | ไม่มี | จำนวน tick ต่อราคา (tick volume) |
| Bubble ไม้ใหญ่ | ขนาดไม้แต่ละไม้ | ไม่มี | bubble ต่อแท่งเมื่อ activity ≥ 1.5 เท่าค่าเฉลี่ย |
| Liquidity heatmap | DOM + ประวัติ DOM | ไม่มี และ Strategy Tester ไม่มีประวัติ DOM | ไม่ใช้ ใช้ POC/HVN/VAH/VAL/PDH/PDL เป็นระดับ liquidity แทน |

ถ้าเปลี่ยนไปเทรดทองฟิวเจอร์ส (GC/MGC) ผ่านโบรก MT5 ที่ส่งข้อมูลตลาดจริง EA จะตรวจพบ tick ที่มี `TICK_FLAG_BUY/SELL` แล้วใช้ volume จริงกับฝั่งผู้เคาะเองอัตโนมัติ (`InpFlowSource = Auto`)

ในโหมด proxy ค่า delta จาก tick rule จะไปทางเดียวกับทิศของแท่งเป็นส่วนใหญ่ สัญญาณจึงหมายถึง "แท่งที่ tick หนาแน่นผิดปกติ มีแรงกดทางหนึ่ง แต่ปิดกลับจากระดับ profile" ไม่ใช่ absorption จาก order flow จริง

## กติกาเข้า (ไม่โกงอนาคต)

ทุกอย่างคำนวณจากแท่งที่ปิดแล้ว (แท่ง 1) และเข้าที่ open ของแท่งถัดไป

1. **ระดับราคา** คำนวณจาก tick ก่อนแท่ง 1 เท่านั้น:
   - composite profile ของ 3 วันที่ปิดแล้ว + profile ของวันนี้ถึงแท่ง 2
   - POC, Value Area 70% (VAH/VAL), HVN 8 ตัวที่แรงที่สุด (ยอด local ภายใน ±10 bin และ ≥ 1.5 เท่าค่าเฉลี่ย bin)
   - High/Low ของเมื่อวาน (PDH/PDL)
2. **Activity** ของแท่ง 1 ≥ 1.5 เท่าค่าเฉลี่ย 60 แท่งก่อนหน้า
3. **Delta z-score** ของแท่ง 1 เทียบ 60 แท่งก่อนหน้า:
   - Buy: z ≤ −1.5 (ฝั่งขายรุกหนัก)
   - Sell: z ≥ +1.5
4. **ไส้แท่งแตะระดับ:**
   - Buy: low ลงมาถึงระดับ (ห่างไม่เกิน 0.25 ATR) แต่ทะลุไม่เกิน 0.5 ATR และปิดกลับเหนือระดับ
   - Sell: กลับด้าน
5. **ปิดแบบปฏิเสธ:** close อยู่ช่วงบน ≥ 55% ของแท่ง (Buy) หรือช่วงล่าง ≤ 45% (Sell)
6. **STRONG LIQUIDITY** = ระดับนั้นซ้อนกันอย่างน้อย 2 ประเภท เช่น HVN + PDL ตั้ง `InpRequireStrong = true` ถ้าจะเทรดเฉพาะกรณีนี้

## กติกาออก

- **SL:** เลยปลายไส้แท่งไป 0.25 ATR (อย่างน้อย 0.4 ATR และไม่ต่ำกว่า stops level + spread)
- **TP:** ระดับถัดไปที่ใกล้ที่สุด (HVN/POC/VA/PD) ที่ให้ ≥ 1.5R
  - วาง TP ก่อนถึงระดับ 0.1 ATR และจำกัดไม่เกิน 4R
  - ถ้าไม่มีระดับที่เข้าเกณฑ์ ใช้ 2R
- **Break-even:** ถึง +1R เลื่อน SL ไป entry + 0.05R
- **Time stop:** 48 แท่ง
- **ปิดก่อนสุดสัปดาห์:** วันศุกร์ตั้งแต่ 20:00 (เวลา server)

## การป้องกัน

- **บัญชีจริง:** `InpDemoOnly = true` ไม่ให้รันบนบัญชีจริง
- **ขนาดไม้:** risk 0.5% ของ equity ต่อไม้ คำนวณ lot ด้วย `OrderCalcProfit` (ตั้ง 1.0 ได้)
  - ถ้า lot ขั้นต่ำเสี่ยงเกิน 1.25 เท่าของเป้า จะข้ามไม้ ไม่ปัดขึ้นจนเสี่ยงเกิน
- **จำนวนออเดอร์:** ไม่จำกัดจำนวนไม้ต่อวันและจำนวนออเดอร์ที่ถือพร้อมกัน (`0` = ไม่จำกัด ตั้งเพดานได้)
- **ตัดขาดทุนรายวัน 7% (v1.10):** เช็กทุก tick
  - equity ลดลง 7% จาก equity ต้นวัน → ปิดทุกออเดอร์ของ EA นี้ทันที
  - หลังจากนั้นทั้งวัน: เข้าเฉพาะสัญญาณที่ตรงกับเทรนด์ H1 ไม่ต้องรอ สัญญาณแรกที่ตรงเทรนด์เข้าได้เลย
  - เทรนด์ H1 จากแท่งที่ปิดแล้ว: ขาขึ้น = EMA50 > EMA200 และ close > EMA50, ขาลง = กลับด้าน, นอกนั้น = ไม่เข้า
  - ถ้าขาดทุนอีก 7% (นับจาก equity ตอนตัดครั้งก่อน) จะตัดซ้ำ
  - ขึ้นวันใหม่: กลับเป็นโหมดปกติ
  - `InpTrendFilter = Always` ถ้าจะใช้ตัวกรองเทรนด์ตลอดเวลา
- **Kill switch 20% (v1.10):** equity ต่ำกว่าจุดสูงสุด 20% → ปิดทุกออเดอร์ของ EA นี้และหยุดเทรด
  - จำสถานะไว้ใน Global Variables แม้รีสตาร์ท MT5 ก็ยังหยุดอยู่ ปลดด้วย `InpResetKillSwitch = true`
- **ข้อควรรู้:** ทั้งสองกฎใช้ equity ของทั้งบัญชี ถ้ามี EA อื่นรันบัญชีเดียวกัน ผลขาดทุนของ EA นั้นนับรวมด้วย แต่ปิดเฉพาะออเดอร์ของ EA นี้ (magic + symbol)
- **ตัวกรอง:** spread ≤ 0.40 และเปิดเฉพาะช่วง 07–20 (เวลา server; Exness = UTC)

## สิ่งที่แสดงบนกราฟ

แสดงเฉพาะบนกราฟจริง หรือใน Strategy Tester โหมด Visual

- **Volume profile ด้านขวา:**
  - สีทอง = POC
  - สีส้ม = HVN
  - สีน้ำเงิน = value area
  - สีเทา = นอก value area
- **เส้นระดับ:**
  - POC = ทองทึบ
  - HVN = ส้มประ
  - VAH/VAL = จุดน้ำเงิน
  - PDH/PDL = แดง/เขียว
- **Bubble:**
  - เขียว = แรงซื้อสุทธิ, แดง = แรงขายสุทธิ
  - ขนาด = activity เทียบค่าเฉลี่ย
- **ลูกศรสัญญาณ + ข้อความ** เช่น `ABSORPTION @ HVN+PDL | STRONG LIQUIDITY`
- **แผงสถานะมุมซ้ายบน:**
  - แหล่งข้อมูล flow, volume, delta ของแท่งล่าสุด
  - POC/VAH/VAL, สถานะ และสัญญาณล่าสุด

## วิธีทดสอบ

1. คัดลอก `OrderFlowAbsorptionEA.mq5` ไปไว้ที่ `MQL5/Experts/` แล้วกด F7 ใน MetaEditor
2. ตั้ง Strategy Tester:
   - Symbol: XAUUSDm, TF: **M5** (ค่าทุกตัวนับเป็นแท่งและตั้งไว้สำหรับ M5)
   - Modelling: **Every tick based on real ticks** — ห้ามใช้ 1 minute OHLC เพราะ tick ที่สร้างขึ้นทำให้ค่า flow ไม่มีความหมาย ถ้า journal ขึ้น `WARNING: only ... ticks per minute` แปลว่า modelling ผิด
   - เปิด Visual mode ถ้าต้องการดู profile/bubble/สัญญาณ (ช้ากว่าปกติ)
3. ดู journal ว่ามี `Flow source: TICK-RULE PROXY` บน XAUUSDm (ถูกต้อง) และไม่มี `[Invalid stops]` / `[Invalid volume]`

## ก่อนเชื่อผล backtest

คลิปต้นทางเป็นคลิปโฆษณา ป้ายกำไรในคลิปเลือกช่วงที่ได้มาแสดง ไม่ได้บอกว่ามี edge ให้ทดสอบ EA นี้แบบเดียวกับระบบอื่น:

- ใช้ค่า default ก่อน อย่า optimize ช่วงเวลาเดียวกับที่ใช้ตัดสิน
- แยกผลรายปีและรายฝั่ง (buy/sell) ดูกำไรเป็นหน่วย R
- เทียบกับการเข้าแบบสุ่มที่ใช้ชั่วโมง ฝั่ง SL/TP และขนาดไม้เดียวกัน
- เพิ่ม spread ×1.5 แล้วดูว่า PF ยังเกิน 1 หรือไม่
- ผ่านแล้วค่อย forward test บนบัญชี demo

## Inputs หลัก

| Input | ค่าเริ่มต้น | ความหมาย |
|---|---|---|
| `InpFlowSource` | Auto | Auto / Real / Tick rule |
| `InpBinSize` | 0.50 | ขนาด bin ของ profile (หน่วยราคา) |
| `InpProfileDays` | 3 | จำนวนวันที่ปิดแล้วใน composite profile |
| `InpMaxHVN` | 8 | เก็บ HVN ที่แรงที่สุดกี่ตัว |
| `InpMinVolRatio` | 1.5 | activity ของแท่งเทียบค่าเฉลี่ย |
| `InpMinDeltaZ` | 1.5 | delta z-score ขั้นต่ำของฝั่งที่รุก |
| `InpLevelTolATR` / `InpMaxPierceATR` | 0.25 / 0.50 | ระยะที่ไส้ต้องถึงระดับ / ทะลุได้สูงสุด |
| `InpMinCloseLoc` | 0.55 | ตำแหน่ง close ที่ถือว่าปฏิเสธ |
| `InpRequireStrong` | false | เทรดเฉพาะระดับที่ซ้อนกันอย่างน้อย 2 ประเภท |
| `InpRiskPercent` | 0.5 | % equity ต่อไม้ |
| `InpMinRR` / `InpMaxRR` / `InpDefaultRR` | 1.5 / 4.0 / 2.0 | R:R ของ TP |
| `InpSessionStartHour` / `InpSessionEndHour` | 7 / 20 | ช่วงเวลาเทรด (เวลา server) |
| `InpMaxSpreadPrice` | 0.40 | spread สูงสุด (หน่วยราคา) |
| `InpMaxTradesPerDay` / `InpMaxOpenPositions` | 0 / 0 | เพดานไม้ต่อวัน / ออเดอร์พร้อมกัน (0 = ไม่จำกัด) |
| `InpDailyLossPct` | 7.0 | ขาดทุนรายวันถึงเท่านี้ → ปิดทุกออเดอร์ แล้วเข้าเฉพาะตามเทรนด์ |
| `InpMaxDDPct` | 20.0 | DD จากจุดสูงสุดถึงเท่านี้ → ปิดทุกออเดอร์และหยุดเทรด |
| `InpTrendFilter` | After breaker | Off / หลังตัดขาดทุนรายวัน / ตลอดเวลา |
| `InpTrendTF` / `InpTrendFastEMA` / `InpTrendSlowEMA` | H1 / 50 / 200 | นิยามเทรนด์ |
