# mt5-ea-dev

ปลั๊กอิน Claude Code สำหรับพัฒนา Expert Advisor (EA) บน MetaTrader 5 ด้วย MQL5

## มีอะไรบ้าง

| ส่วน | ชื่อ | ทำอะไร |
|------|------|--------|
| คำสั่ง | `/new-ea <ชื่อ> [กลยุทธ์]` | สร้าง EA ใหม่จากเทมเพลต แล้วปรับตามกลยุทธ์ที่บอก |
| คำสั่ง | `/review-ea <ไฟล์.mq5>` | ตรวจโค้ดหาบั๊กที่ทำให้เสียเงิน เช่น ไม่มี SL, lot ผิด, repaint, ไม่กรอง magic |
| คำสั่ง | `/backtest-report <ไฟล์รายงาน>` | สรุปรายงาน Strategy Tester และบอกว่าผลน่าเชื่อถือแค่ไหน |
| Skill | `mql5-ea-development` | แนวทางเขียน MQL5 ที่ Claude ใช้อัตโนมัติเมื่อแก้ไฟล์ .mq5/.mqh |
| Agent | `mql5-reviewer` | ผู้ตรวจโค้ดที่ `/review-ea` เรียกใช้ |

เทมเพลต EA อยู่ที่ `skills/mql5-ea-development/templates/EA_Template.mq5` มีการคำนวณ lot จาก % ความเสี่ยง, ตรวจ spread, เปิดได้ 1 ออเดอร์ต่อ magic, และอ่านสัญญาณเฉพาะแท่งที่ปิดแล้ว

## ติดตั้ง

ใน Claude Code:

```
/plugin marketplace add joker11500/claude-ai-mcp
/plugin install mt5-ea-dev@joker-trading-tools
```

หรือทดสอบจากโฟลเดอร์ในเครื่อง:

```bash
claude --plugin-dir ./plugins/mt5-ea-dev
```

## ข้อจำกัด

Claude คอมไพล์ MQL5 ไม่ได้ ต้องกด F7 ใน MetaEditor แล้วส่ง error กลับมาให้ Claude แก้
