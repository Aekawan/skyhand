<div align="center">

<a href="https://skyhand.sikram.co"><img src="docs/media/icon.png" alt="ไอคอน Skyhand" width="128" height="128"></a>

# Skyhand

**Mac ของคุณ บน iPhone ภาพลื่น หน่วงต่ำ ควบคุมได้จริง เข้ารหัสจากต้นทางถึงปลายทาง ไม่ต้องสมัครบัญชี**

[![ดาวน์โหลดสำหรับ Mac](https://img.shields.io/badge/Download-Mac%20app-1f1f23?style=for-the-badge&logo=apple&logoColor=white&labelColor=1f1f23)](https://skyhand.sikram.co/#get)
[![แอป iPhone](https://img.shields.io/badge/iPhone%20app-TestFlight%20beta-0A84FF?style=for-the-badge&logo=appstore&logoColor=white)](https://skyhand.sikram.co/#get)
[![เว็บไซต์](https://img.shields.io/badge/skyhand.sikram.co-ECE7DD?style=for-the-badge&logo=safari&logoColor=1f1f23)](https://skyhand.sikram.co)

[![Platforms](https://img.shields.io/badge/platforms-macOS%2014%2B%20%7C%20iOS%2017%2B-0A84FF)](#-ความต้องการของระบบ)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138)](Package.swift)
[![Video](https://img.shields.io/badge/video-HEVC%20%C2%B7%2060%20fps-34C759)](#-ทำอะไรได้บ้าง)
[![Encryption](https://img.shields.io/badge/encryption-end--to--end-BF5AF2)](#-ความปลอดภัย)
[![Account](https://img.shields.io/badge/account-none-34C759)](#-การจับคู่)
[![License: MPL 2.0](https://img.shields.io/badge/license-MPL_2.0-8E8E93)](LICENSE)

[English](README.md) · ภาษาไทย

</div>

<p align="center">
  <a href="https://skyhand.sikram.co"><img src="docs/media/demo.gif" alt="iPhone แสดงจอ Mac แบบสด เลื่อนเมาส์และลากหน้าต่างจากมือถือ แล้วซ่อนจอ Mac ด้วยม่านจอ" width="800"></a>
</p>
<p align="center"><sub>ภาพประกอบ ใช้ข้อมูลตัวอย่าง การ์ดขออนุมัติของ coding agent ที่เห็นช่วงกลางเป็นส่วนของ<a href="#-open-core-กับแอป-skyhand">แอป Skyhand</a> ไม่ได้อยู่ใน repository นี้</sub></p>

repository นี้คือ **open core** ของ Skyhand ได้แก่ แอปฝั่ง Mac (host) โปรโตคอลและการเข้ารหัส และแอป iPhone / iPad
ส่วนพื้นฐาน คุณอ่านได้ว่าภาพหน้าจอและการกดคีย์เดินทางอย่างไร build ทั้งสองแอปเองได้ และใช้งานได้โดยไม่ต้องพึ่ง
server ของเรา แอปที่เผยแพร่ในชื่อ Skyhand คือโค้ดชุดนี้บวกส่วนที่ไม่เปิด ดูเส้นแบ่งได้ที่
[หัวข้อด้านล่าง](#-open-core-กับแอป-skyhand)

## 📑 สารบัญ

- [🚀 ทำอะไรได้บ้าง](#-ทำอะไรได้บ้าง)
- [📸 ภาพหน้าจอ](#-ภาพหน้าจอ)
- [🛡️ ใช้กับเครื่องของคุณเท่านั้น](#️-ใช้กับเครื่องของคุณเท่านั้น)
- [📦 ดาวน์โหลด](#-ดาวน์โหลด)
- [🧩 open core กับแอป Skyhand](#-open-core-กับแอป-skyhand)
- [🛠 build จาก source](#-build-จาก-source)
- [🤝 การจับคู่](#-การจับคู่)
- [🧱 โครงสร้าง](#-โครงสร้าง)
- [🔌 เส้นทางการเชื่อมต่อ](#-เส้นทางการเชื่อมต่อ)
- [🔐 ความปลอดภัย](#-ความปลอดภัย)
- [📋 ความต้องการของระบบ](#-ความต้องการของระบบ)
- [❓ คำถามที่พบบ่อย](#-คำถามที่พบบ่อย)
- [🧰 แก้ปัญหา](#-แก้ปัญหา)
- [🚧 แผนงาน](#-แผนงาน)
- [💛 ร่วมพัฒนา](#-ร่วมพัฒนา)
- [📄 สัญญาอนุญาต](#-สัญญาอนุญาต)

---

## 🚀 ทำอะไรได้บ้าง

### 🖥️ ดูจอ Mac แบบสดและควบคุมได้

<table>
  <tr>
    <td width="250" align="center"><img src="docs/media/phone-stream.png" alt="จอ Mac บน iPhone พร้อมแผงควบคุม" width="220"></td>
    <td>

- **ภาพสด หน่วงต่ำ** จับภาพด้วย ScreenCaptureKit เข้ารหัสด้วยฮาร์ดแวร์เป็น HEVC (หรือ H.264) สูงสุด 60 fps ส่งผ่าน UDP พร้อมการแก้ข้อมูลหาย (FEC) และปรับ bitrate ตามเครือข่าย ถ้า UDP ใช้ไม่ได้จะใช้ TCP แทน ตอนจอนิ่งแทบไม่ใช้เน็ต
- **แตะ แทร็กแพด และคีย์บอร์ด** โหมดแทร็กแพด โหมดแตะตรงจุด เลื่อนสองนิ้ว คลิกขวา ลากแล้ววาง ซูมได้ถึง 6 เท่า มีแถบปุ่ม ⌘ ⌥ ⌃ ⇧ Esc Tab และลูกศร คีย์บอร์ดและเมาส์ที่ต่อกับ iPad ใช้ได้ทันที
- **พิมพ์ที่นี่** พิมพ์หรือพูดบนมือถือด้วยภาษาอะไรก็ได้ แล้วส่งไปพิมพ์บน Mac ภาษาไทยและอีโมจิไปครบ
- **เสียงจาก Mac มาที่มือถือ** ปรับความสว่างและเสียง ล็อก พักเครื่อง และรีสตาร์ต

</td>
  </tr>
</table>

### 🕶️ ซ่อนจอ Mac ระหว่างที่คุณทำงาน

<table>
  <tr>
    <td width="330" align="center"><img src="docs/media/scene-curtain.jpg" alt="จอ Mac เป็นสีดำ ขณะที่ iPhone ยังเห็นหน้าจอครบ" width="300"></td>
    <td>

**ม่านจอ (Privacy Curtain)** ทำให้จอของ Mac เป็นสีดำ คนที่อยู่หน้าเครื่องจึงไม่เห็นว่าคุณทำอะไร ส่วน iPhone ยังเห็นทุกอย่างและแตะสั่งงานได้ตามปกติ

- ม่านยังอยู่แม้คุณตัดการเชื่อมต่อแล้ว
- ปิดม่านได้จากมือถือ หรือใส่รหัสผ่านของ Mac ที่หน้าเครื่อง
- ไม่ต้องหรี่แสงจอหรือล็อกเครื่องเพื่อกันคนมอง

</td>
  </tr>
</table>

### 🪟 เลือกแอป หน้าต่าง หรือจอ

<p align="center"><img src="docs/media/scene-apps.jpg" alt="รายการ Apps and windows บน iPhone ข้าง Mac ที่ต่อสองจอ" width="820"></p>

<table>
  <tr>
    <td align="center" width="33%"><img src="docs/media/scene-switcher.jpg" alt="ตัวสลับแอปของ Mac ที่เปิดค้างจาก iPhone" width="270"><br><sub><b>สลับแอป</b><br>ใช้ตัวสลับแอป ⌘Tab ของ Mac เอง สั่งจากมือถือ</sub></td>
    <td align="center" width="33%"><img src="docs/media/scene-displays.jpg" alt="iPhone แสดงจอที่สอง" width="270"><br><sub><b>เลือกจอ</b><br>ดูและควบคุมจอไหนของ Mac ก็ได้</sub></td>
    <td align="center" width="33%"><img src="docs/media/scene-window.jpg" alt="iPhone แสดงหน้าต่าง Terminal หน้าต่างเดียว" width="270"><br><sub><b>หน้าต่างเดียว</b><br>หน้าต่างเดียวเต็มจอมือถือ แม้บน Mac จะมีหน้าต่างอื่นบังอยู่</sub></td>
  </tr>
</table>

เปิดแอปที่ยังไม่ได้เปิด ดึงแอปขึ้นมาข้างหน้า สลับ Space เปิด Mission Control หรือ Spotlight ได้จากปุ่มที่ออกแบบมาให้กดด้วยนิ้วโป้ง

### 📋 ย้ายของระหว่างสองเครื่อง

- **คลิปบอร์ดสองทาง** ข้อความ รูป และไฟล์ รายการที่โปรแกรมจัดการรหัสผ่านทำเครื่องหมายว่าเป็นความลับจะไม่ถูกส่ง
- **ไฟล์สองทาง** เปิดดูโฟลเดอร์หลักบน Mac ดาวน์โหลดเข้าแอป Files อัปโหลดรูป วิดีโอ และไฟล์ ชื่อซ้ำจะไม่เขียนทับของเดิม
- **ส่งไปที่ Mac** คำตอบสั้น (`y`, `n`, Enter, Esc, Ctrl-C) ข้อความที่บันทึกไว้ รหัสใช้ครั้งเดียว ลิงก์ที่จะเปิดบน Mac และช่องซ่อนข้อความสำหรับรหัสผ่าน ซึ่งส่งไปพิมพ์ทีละปุ่มโดยไม่ผ่านคลิปบอร์ด

### 🔎 อ่านและเฝ้าดูหน้าจอ

- **เลือกพื้นที่ แล้วค่อยตัดสินใจ** ลากกรอบบนส่วนไหนของจอ Mac ก็ได้ เพื่อคัดลอกข้อความ (Apple Vision ไทยและอังกฤษ) บันทึกเป็นรูป แปลบนเครื่อง หรือจับภาพหน้ายาว
- **เฝ้าดูพื้นที่** เช่น "แจ้งฉันเมื่อ log ขึ้นคำว่า *succeeded*" หรือ "เมื่อส่วนนี้หยุดเปลี่ยน" Mac เป็นคนเฝ้า แล้วมือถือได้รับแจ้งเตือน

### 🏠 เห็น Mac ก่อนเปิดจอ

- **หน้าแรกแสดง Mac เครื่องที่คุณใช้จริง** Mac บอกรุ่นและสีของตัวเอง แอปวาดเครื่องนั้นพร้อมภาพพื้นหลังจริงของเครื่อง
- **ดูสถานะได้โดยไม่ต้องเปิดจอ** ล็อกอยู่ไหม ซ่อนจออยู่ไหม แบตเหลือเท่าไร
- **สั่งจากตรงนั้นได้เลย** ล็อก พักเครื่อง ซ่อนจอ ปิดไฟจอ หรือปิดเสียง

### 🧳 เมื่อไม่ได้อยู่หน้าเครื่อง

<table>
  <tr>
    <td width="230" align="center"><img src="docs/media/away.jpg" alt="หน้า Use away from home" width="200"></td>
    <td>

- **เลือกเส้นทางเอง** Wi-Fi เดียวกัน, IPv6, พอร์ตที่ router เปิดให้ (PCP, NAT-PMP, UPnP), Tailscale หรือ relay ที่คุณตั้งค่าไว้ ดู[เส้นทางการเชื่อมต่อ](#-เส้นทางการเชื่อมต่อ)
- **ปลดล็อกจากมือถือ** helper (ไม่บังคับ) พิมพ์รหัสผ่านของ Mac ที่หน้าล็อกหรือหน้า login ให้ และรีสตาร์ตผ่าน FileVault ได้หนึ่งครั้ง รหัสผ่านเก็บใน Keychain ของ iPhone และต้องใช้ Face ID หรือรหัสเครื่องทุกครั้งที่อ่าน
- **เชื่อมต่อใหม่เอง** เมื่อเครือข่ายเปลี่ยน และจำเส้นทางที่ใช้ได้
- **Widget และ Siri** ภาษาอังกฤษและภาษาไทย

</td>
  </tr>
</table>

## 📸 ภาพหน้าจอ

ส่วนพื้นฐาน ซึ่ง repository นี้ build ได้:

<table>
  <tr>
    <td align="center" width="25%"><img src="docs/media/stream-basic.jpg" alt="ภาพสดและการควบคุม" width="200"><br><sub><b>ภาพสดและการควบคุม</b></sub></td>
    <td align="center" width="25%"><img src="docs/media/apps.jpg" alt="แอปและหน้าต่าง" width="200"><br><sub><b>แอปและหน้าต่าง</b></sub></td>
    <td align="center" width="25%"><img src="docs/media/curtain.jpg" alt="ม่านจอ" width="200"><br><sub><b>ม่านจอ</b></sub></td>
    <td align="center" width="25%"><img src="docs/media/away.jpg" alt="ใช้นอกบ้าน" width="200"><br><sub><b>ใช้นอกบ้าน</b></sub></td>
  </tr>
</table>

ส่วนที่แอป Skyhand เพิ่มให้ ([ไม่ได้อยู่ใน repository นี้](#-open-core-กับแอป-skyhand)):

<table>
  <tr>
    <td align="center" width="25%"><img src="docs/media/approve.jpg" alt="อนุมัติขั้นตอนของ agent" width="160"><br><sub><b>อนุมัติขั้นตอนของ agent</b></sub></td>
    <td align="center" width="25%"><img src="docs/media/wall.jpg" alt="Agent Wall" width="160"><br><sub><b>Agent Wall</b></sub></td>
    <td align="center" width="25%"><img src="docs/media/proof.jpg" alt="Proof card" width="160"><br><sub><b>Proof card</b></sub></td>
    <td align="center" width="25%"><img src="docs/media/lease.jpg" alt="Delegation lease" width="160"><br><sub><b>Delegation lease</b></sub></td>
  </tr>
</table>

ทุกภาพมาจากแอป Skyhand และใช้ข้อมูลตัวอย่าง ดูเพิ่มได้ที่ **[skyhand.sikram.co](https://skyhand.sikram.co)**

## 🛡️ ใช้กับเครื่องของคุณเท่านั้น

Skyhand ให้มือถือที่จับคู่แล้วเห็นและควบคุม Mac ได้ทั้งเครื่อง ใช้กับ Mac ของตัวเอง หรือเครื่องที่เจ้าของอนุญาตแล้วเท่านั้น

- **อย่าติดตั้งเพราะมีคนโทรหรือทักมาบอก** ไม่ว่าจะอ้างว่าเป็นธนาคาร ตำรวจ หรือฝ่ายซัพพอร์ต และอย่าให้ใครสแกนหรือส่งภาพ QR จับคู่ให้ใคร เราไม่มีการติดต่อไปขอให้คุณจับคู่เครื่อง
- **ดูว่าใครต่ออยู่** เปิดเมนู Skyhand บนแถบเมนูของ Mac จะเห็นชื่อเครื่องที่ต่ออยู่ และกด **Disconnect** ได้ทันที
- **ไม่รู้จักเครื่องไหน** ไปที่ **Paired devices** แล้วเลือก **Unpair…** จากนั้นเปลี่ยนรหัสผ่านของ Mac

ห้ามใช้ Skyhand แอบดูหรือควบคุมเครื่องของคนอื่น ซึ่งอาจผิดกฎหมาย ถ้าพบคนนำไปใช้ในทางที่ผิด แจ้งได้ที่ support@sikram.co

## 📦 ดาวน์โหลด

| | |
|---|---|
| **แอป Mac** | ดาวน์โหลดไฟล์ติดตั้ง (ผ่านการรับรองจาก Apple แล้ว) ได้ที่ **[skyhand.sikram.co](https://skyhand.sikram.co/#get)** แอปอัปเดตตัวเองได้ นี่คือแอปที่เผยแพร่ คือโค้ดชุดนี้บวกส่วนที่ไม่เปิด |
| **แอป iPhone และ iPad** | เปิดให้ทดสอบผ่าน TestFlight ของ Apple รับจำนวนจำกัด ลิงก์อยู่ที่ **[skyhand.sikram.co](https://skyhand.sikram.co/#get)** ส่วนรุ่นบน App Store อยู่ระหว่างการตรวจ หรือจะ [build จาก source](#-build-จาก-source) ก็ได้ |
| **จาก source** | ทุกอย่างใน repository นี้ build และใช้งานได้ด้วยตัวเอง ดู [build จาก source](#-build-จาก-source) |

## 🧩 open core กับแอป Skyhand

| | ใน repository นี้ | แอป Skyhand |
|---|:---:|:---:|
| แอปฝั่ง Mac: จับภาพ เข้ารหัสวิดีโอ ส่งคำสั่ง บริการต่าง ๆ | ✅ | ✅ |
| โปรโตคอล การจับคู่ handshake การเข้ารหัส | ✅ | ✅ |
| แอป iPhone และ iPad: ภาพสด ควบคุม คีย์บอร์ด พิมพ์ | ✅ | ✅ |
| คลิปบอร์ดและส่งไฟล์สองทาง | ✅ | ✅ |
| แอป หน้าต่าง จอ และ Space | ✅ | ✅ |
| ข้อความบนจอ จับภาพหน้ายาว เฝ้าดูพื้นที่ | ✅ | ✅ |
| ม่านจอ (Privacy Curtain) | ✅ | ✅ |
| helper ปลดล็อก และรีสตาร์ตผ่าน FileVault | ✅ | ✅ |
| จับคู่ด้วย QR code หรือ Apple Account เดียวกัน | ✅ | ✅ |
| Widget และคำสั่ง Siri | ✅ | ✅ |
| relay ที่คุณตั้งเอง ทั้งตัว server และฝั่งแอป | ✅ | ✅ |
| relay ที่เราให้บริการ (Skyhand Wind) | — | ✅ |
| การแจ้งเตือนผ่านบริการ push ของ Apple | — | ✅ |
| coding agent: สั่งงาน อนุมัติบนมือถือ command mode | — | ✅ |
| Agent Wall, Proof Card, Delegation Lease, Rewind | — | ✅ |
| Live Activity | — | ✅ |
| Skyhand Pro และการซื้อในแอป | — | ✅ |

โค้ดชุดนี้ build และใช้งานได้โดยไม่มีส่วนที่ไม่เปิด ใช้โปรโตคอลเดียวกับแอปที่เผยแพร่ (เวอร์ชัน 5) และข้ามข้อความของ
ฟีเจอร์ที่ตัวเองไม่มี bundle id ในชุดนี้เป็นค่าตัวอย่าง (`com.example.skyhand…`) แอปที่ build จากที่นี่จึงไม่อ้างตัวเป็น
แอปทางการ

## 🛠 build จาก source

```bash
swift build
swift test
scripts/selftest.sh          # จับคู่, UDP ที่มีข้อมูลหาย, H.264, TCP, ปฏิเสธอุปกรณ์ที่ไม่ได้จับคู่; ไม่ต้องให้สิทธิ์ใด ๆ
```

**1. ตั้งค่าในเครื่อง** ไฟล์ทั้งสองอยู่ใน .gitignore ข้อมูลส่วนตัวจึงไม่ถูก commit ให้ใช้ bundle id ของคุณเอง

```bash
cp Config/Local.example.xcconfig Config/Local.xcconfig   # DEVELOPMENT_TEAM, SKYHAND_BUNDLE_ID
cp Config/local.example.env      Config/local.env         # SIGN_IDENTITY (ไม่บังคับ)
```

**2. แอป Mac**

```bash
scripts/make-app.sh                 # build, sign แล้วติดตั้งที่ ~/Applications/Skyhand.app
scripts/make-app.sh --login-agent   # และเปิดเองตอน login
```

จากนั้นเปิดสิทธิ์ **Screen Recording** และ **Accessibility** ให้ Skyhand ใน System Settings › Privacy & Security
ควร sign ด้วยใบรับรองจริง ถ้า sign แบบ ad-hoc macOS จะลืมสิทธิ์ทั้งสองทุกครั้งที่ build ใหม่

**3. แอป iPhone**

```bash
brew install xcodegen
cd iOS && xcodegen generate && open Skyhand.xcodeproj
```

เลือกอุปกรณ์แล้ว run scheme `Skyhand` ไฟล์ `.xcodeproj` สร้างขึ้นอัตโนมัติและอยู่ใน .gitignore ให้แก้ที่
`iOS/project.yml` ไม่ใช่ที่ไฟล์ project

**4. ไม่บังคับ: helper ปลดล็อก** (ปลดล็อกจากมือถือ และรีสตาร์ตผ่าน FileVault)

```bash
sudo /bin/zsh -f scripts/install-helper.sh               # ติดตั้ง จะบอกว่าใครเซ็น helper แล้วถามก่อน
sudo /bin/zsh -f scripts/install-helper.sh --uninstall
```

| Path | มีอะไรอยู่ |
|---|---|
| `Sources/RemoteProtocol` | รูปแบบข้อมูล การจับคู่และ handshake ช่องทางเข้ารหัส การแบ่ง packet ของ UDP และ FEC การตรวจ NAT |
| `Sources/RemoteMedia` | ตัวช่วยของ CoreMedia |
| `Sources/RemoteClient` | client ที่แอป iPhone และตัวทดสอบใช้ร่วมกัน |
| `Sources/SkyhandHost` | แอปฝั่ง Mac (อยู่ที่ menu bar) และโหมด root helper |
| `Sources/SkyhandViewer` | client สำหรับทดสอบบน Mac แบบ command line และแบบหน้าต่าง |
| `Tests/` | unit test |
| `relay/` | ตัว relay server (Go ใช้แค่ standard library) และวิธีตั้งใช้เอง |
| `iOS/` | แอป iPhone และ iPad กับ widget (XcodeGen `project.yml`) |
| `Localization/` | String Catalog ของแอป Mac (อังกฤษ ไทย) |
| `scripts/` | script สำหรับ build ติดตั้ง และทดสอบตัวเอง |
| `Config/` | ตัวอย่างการตั้งค่า ค่าของคุณเองอยู่ในสำเนาที่ไม่ถูก commit |

## 🤝 การจับคู่

**ด้วย QR code**

1. บน Mac เปิดเมนู Skyhand แล้วเลือก **Pair a new iPhone…** จะมี QR code ขึ้นมา
2. บนมือถือ แตะ **Pair a Mac** แล้วสแกน
3. เสร็จ การจับคู่ไม่หมดอายุ ครั้งต่อไปแอปจะเชื่อมต่อกับ Mac เครื่องล่าสุดเอง

**ด้วย Apple Account เดียวกัน ไม่ต้องสแกน** เมื่อ Mac และ iPhone ใช้ Apple Account เดียวกันและเปิด iCloud Keychain
Mac จะขึ้นในแอปเอง ครั้งแรกยืนยันด้วย Face ID บน iPhone และกด **Allow** บน Mac Mac เก็บข้อมูลหนึ่งรายการใน
iCloud Keychain ของคุณ ซึ่ง Apple เข้ารหัสจากต้นทางถึงปลายทาง Skyhand ไม่มี server สำหรับส่วนนี้ แอป Mac ที่ build
เองต้องมี provisioning profile จึงจะเข้ากลุ่ม Keychain ที่ใช้ร่วมกันได้ (ดูส่วนบนของ `scripts/make-app.sh`)

ยกเลิกการจับคู่ของมือถือได้จากเมนูบน Mac ถ้า key ของ Mac เปลี่ยน แอปจะหยุดและแจ้งให้ทราบ

## 🧱 โครงสร้าง

```mermaid
flowchart LR
  subgraph Phone["iPhone / iPad"]
    App["Skyhand app<br/>(SwiftUI, RemoteClient)"]
    Widget["Widget + Siri"]
    KC[("Keychain<br/>device key, Mac password")]
  end

  subgraph Mac["Mac"]
    Host["Skyhand host (menu bar app)<br/>ScreenCaptureKit, VideoToolbox,<br/>input, clipboard, files, OCR"]
    Helper["Root helper (optional)<br/>unlock, FileVault restart"]
  end

  Relay["A relay (optional,<br/>relay/)"]

  App <-- "TCP control + UDP video<br/>sealed with session keys" --> Host
  App -. "sealed unlock request" .-> Helper
  Host <-- "local socket,<br/>code signature checked" --> Helper
  App -. "when no direct path exists" .- Relay
  Relay -. "outbound link from the Mac" .- Host
  Widget --> App
  KC --- App
```

| Package target | หน้าที่ |
|---|---|
| `RemoteProtocol` | รูปแบบข้อมูล การจับคู่และ handshake, `SecureChannel`, การแบ่ง packet ของ UDP พร้อม FEC, การตรวจ NAT ใช้ร่วมกันทั้ง macOS และ iOS |
| `RemoteMedia` | ตัวช่วยของ CoreMedia สำหรับสร้าง sample buffer และ parameter set |
| `RemoteClient` | client ที่แอป iPhone และตัวทดสอบใช้ |
| `SkyhandHost` | แอปฝั่ง Mac: จับภาพ เข้ารหัส server ส่งคำสั่งเมาส์และคีย์บอร์ด บริการต่าง ๆ และโหมด root helper |
| `SkyhandViewer` | client แบบ command line และแบบหน้าต่าง สำหรับการพัฒนา |

## 🔌 เส้นทางการเชื่อมต่อ

มือถือลองเส้นทางตามลำดับ แล้วใช้เส้นทางแรกที่ตอบกลับ:

1. **Wi-Fi เดียวกัน** ตรงไปที่ที่อยู่ของ Mac ในวงเดียวกัน
2. **ตรงผ่านอินเทอร์เน็ต** IPv6, พอร์ตที่ router เปิดให้ (PCP, NAT-PMP หรือ UPnP), Tailscale หรือการทะลุ NAT โดยใช้ relay เป็นจุดนัดพบ
3. **relay** ถ้าไม่มีเส้นทางตรงและตั้งค่า relay ไว้ ข้อมูลจะวิ่งผ่าน relay แล้วย้ายไปเส้นทางตรงใน session เดิมเมื่อทำได้

แอปที่ build จากชุดนี้ไม่มี relay จนกว่าคุณจะตั้งค่า ในแอป Mac ที่การตั้งค่า › การเชื่อมต่อ หรือตอน build (`SKYHAND_RELAY_FALLBACK`) relay แค่ส่งต่อข้อมูลที่เข้ารหัสจาก
ต้นทางถึงปลายทางแล้ว ด้วย key ที่ relay ไม่เคยเห็น relay ทำให้การเชื่อมต่อหลุดหรือช้าได้ แต่ดูหน้าจอหรือส่งคำสั่งไม่ได้
ตั้ง relay ของคุณเองบน server เล็ก ๆ เครื่องไหนก็ได้: [relay/README.md](relay/README.md) (ภาษาอังกฤษ)

พอร์ต: host `7420` TCP และ UDP, root helper `7421` TCP (เปลี่ยนได้ทั้งคู่)

## 🔐 ความปลอดภัย

การจับคู่เท่ากับการยื่น Mac ที่ login อยู่ให้อีกเครื่อง มือถือที่จับคู่แล้วเห็นหน้าจอ ส่งคำสั่ง อ่านและเขียนไฟล์ และใช้
คลิปบอร์ดได้ ทุกข้อด้านล่างอยู่ใน repository นี้ให้อ่านได้

- **จับคู่ต่อหน้า** QR code มีที่อยู่ของ Mac ลายนิ้วมือของ public key และรหัสใช้ครั้งเดียว 128 บิต (ใช้ได้ 10 นาที ใช้ได้ครั้งเดียว และยกเลิกเมื่อลองผิด 5 ครั้ง) รหัสนี้ไม่ถูกส่งผ่านเครือข่าย ทั้งสองฝั่งพิสูจน์ว่ารู้รหัสด้วย HMAC ที่ผูกกับ handshake ไม่มี server ไหนเพิ่มอุปกรณ์ให้ได้
- **ตัวตนของอุปกรณ์** แต่ละเครื่องมี key แบบ Ed25519 ที่สร้างบนเครื่องเอง key ของมือถืออยู่ใน Keychain ของ iOS (เฉพาะเครื่องนี้ ไม่อยู่ในข้อมูลสำรอง) key ของ Mac เป็นไฟล์สิทธิ์ 0600 ในโฟลเดอร์ของผู้ใช้
- **handshake** ทั้งสองฝั่งเซ็นข้อมูลที่รวมเวอร์ชันโปรโตคอล key ชั่วคราวแบบ X25519 ชุดใหม่ และค่าสุ่ม มือถือผูกกับ key ของ Mac ส่วน Mac รับเฉพาะมือถือที่จับคู่แล้ว
- **การส่งข้อมูล** ทุก frame และ datagram หลัง handshake เข้ารหัสด้วย ChaCha20-Poly1305 แยก key ตามทิศทางและช่องทาง มีตัวนับและหน้าต่างกันการส่งซ้ำ key เปลี่ยนไปข้างหน้าเรื่อย ๆ ใน session ยาว และ key เก่าถูกลบ
- **รหัสผ่านของ Mac** เก็บใน Keychain ของ iPhone เฉพาะเครื่องนี้ ไม่ขึ้น iCloud และต้องใช้ Face ID หรือรหัสเครื่องทุกครั้งที่อ่าน ตอนที่คุณปลดล็อก รหัสผ่านถูกส่งตรงไปที่ helper บน Mac โดยเข้ารหัสด้วย key จาก handshake ชุดใหม่ แล้วพิมพ์ครั้งเดียว Mac เก็บไว้ในหน่วยความจำเท่านั้น ไม่เขียนลงดิสก์และไม่เขียนลง log
- **ขอบเขตของ root helper** helper (ไม่บังคับ) รับคำสั่งจากมือถือที่จับคู่แล้วเท่านั้น และทำ 3 อย่าง: บอกสถานะล็อก พิมพ์รหัสผ่านที่หน้าล็อกหรือหน้า login และรีสตาร์ตผ่าน FileVault หนึ่งครั้ง มีการจำกัดจำนวนครั้ง และคุยกับแอป Skyhand ที่ sign โดยทีมผู้พัฒนาเดียวกันเท่านั้น

แจ้งปัญหาความปลอดภัยเป็นการส่วนตัวตามที่ [SECURITY.md](SECURITY.md) ระบุ

## 📋 ความต้องการของระบบ

| | ขั้นต่ำ |
|---|---|
| Mac | macOS 14 ขึ้นไป Apple silicon หรือ Intel ที่เข้ารหัส HEVC ด้วยฮาร์ดแวร์ได้ |
| iPhone / iPad | iOS / iPadOS 17 ขึ้นไป |
| เครื่องมือ build | Xcode 16 ขึ้นไป (Swift 6.0) และ [XcodeGen](https://github.com/yonaskolb/XcodeGen) สำหรับ project ของ iOS |
| การ sign | บัญชี Apple Developer สำหรับแอป iPhone ส่วนบน Mac แนะนำใบรับรอง Developer ID หรือ Apple Development |

## ❓ คำถามที่พบบ่อย

**ต้องสมัครบัญชีหรือใช้บริการ cloud ไหม**
ไม่ต้อง จับคู่ด้วย QR code หรือผ่าน iCloud Keychain ของคุณเองเมื่อสองเครื่องใช้ Apple Account เดียวกัน ส่วน relay ไม่บังคับ

**แอปที่ build จากที่นี่เหมือนแอปในเว็บไซต์ไหม**
ส่วน host โปรโตคอล และแอป iPhone พื้นฐานเหมือนกัน แอปที่เผยแพร่เพิ่มส่วนที่ระบุไว้ใน [open core กับแอป Skyhand](#-open-core-กับแอป-skyhand)

**เชื่อมต่อกับ Windows หรือ Linux ได้ไหม**
ไม่ได้ ฝั่ง host รองรับ macOS เท่านั้น ฝั่ง client คือ iPhone และ iPad

**ใช้ได้ไหมถ้า Mac หลับหรือปิดอยู่**
Skyhand กัน Mac ไม่ให้หลับเองระหว่างที่เปิดอยู่ แต่ปลุก Mac ที่หลับสนิทหรือปิดเครื่องไม่ได้ หลังรีสตาร์ต helper ทำให้หน้า login ยังเข้าถึงได้ คุณจึงปลดล็อกจากมือถือได้

**คนที่อยู่หน้า Mac เห็นสิ่งที่ฉันทำไหม**
ไม่เห็นเมื่อเปิดม่านจอ เขาเห็นจอสีดำ ส่วนมือถือของคุณเห็นทะลุม่าน

## 🧰 แก้ปัญหา

| อาการ | ลองทำ |
|---|---|
| จอดำหรือไม่มีภาพ | เปิดสิทธิ์ Screen Recording ให้ Skyhand แล้วปิดและเปิด Skyhand ใหม่ ลองรัน `--check-permissions` |
| แตะและพิมพ์แล้วไม่เกิดอะไร | เปิดสิทธิ์ Accessibility ให้ Skyhand ถ้า build ใหม่ด้วยลายเซ็นอื่น ให้ลบออกแล้วเพิ่มใหม่ |
| สิทธิ์หายทุกครั้งที่ build | คุณ sign แบบ ad-hoc ให้ตั้ง `SIGN_IDENTITY` หรือติดตั้งใบรับรองสำหรับพัฒนา |
| ภาพกระตุก | เปลี่ยนเป็น TCP ในเครือข่ายที่ข้อมูลหายบ่อย ลด `--bitrate` หรือใช้ `--scale 0.5` |
| ปลดล็อกแล้วแจ้งว่าติดต่อ helper ไม่ได้ | ติดตั้งด้วย `scripts/install-helper.sh` และตรวจว่าพอร์ต 7421 เข้าถึงได้ในเส้นทางที่ใช้ |
| Mac ไม่ขึ้นเองบน iPhone | สองเครื่องต้องใช้ Apple Account เดียวกันและเปิด iCloud Keychain รอสักหนึ่งนาที หรือจับคู่ด้วย QR code |

Log: แอป Mac `~/Library/Logs/Skyhand/host.log`, helper `/Library/Logs/Skyhand-helper.log` ทั้งสองไฟล์ไม่มีรหัสผ่าน key
รหัสจับคู่ หรือข้อความในคลิปบอร์ด `scripts/selftest.sh` ทดสอบตั้งแต่ต้นจนจบบน Mac เครื่องเดียวโดยไม่ต้องให้สิทธิ์ใด ๆ และ
`SkyhandViewer --help` อธิบาย client แบบ command line

## 🚧 แผนงาน

- รายการ "แตะปุ่มนี้" สำหรับหน้าต่างของระบบ และวางไฟล์ลงบนแอปที่อยู่ใต้ตัวชี้
- key ใน Secure Enclave สำหรับตัวตนของมือถือ
- unit test เพิ่มเติมนอกเหนือจากชั้นโปรโตคอล

## 💛 ร่วมพัฒนา

ยินดีรับการร่วมพัฒนา เช่น แก้บั๊กที่ชัดเจน ปรับความเร็วที่วัดผลได้ test ที่ยังขาด หรือคำแปลที่ดีขึ้น อ่าน
[CONTRIBUTING.md](CONTRIBUTING.md) และ [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) ส่วนปัญหาความปลอดภัยให้แจ้งเป็นการ
ส่วนตัวตามที่ [SECURITY.md](SECURITY.md) ระบุ

## 📄 สัญญาอนุญาต

โค้ดอยู่ภายใต้ [Mozilla Public License 2.0](LICENSE) สรุปสั้น ๆ คือ ใช้ แก้ไข และรวมกับโค้ดของคุณเองที่ใช้สัญญาแบบไหนก็ได้
แต่ถ้าแก้ไฟล์ในชุดนี้แล้วส่งต่อให้คนอื่น ต้องเปิดส่วนที่แก้ภายใต้สัญญาเดียวกัน ข้อความที่มีผลจริงคือตัวสัญญา

ชื่อและไอคอนของ Skyhand และ Sikram รวมถึงภาพใน `docs/media` ไม่อยู่ภายใต้สัญญานี้ ผู้ที่ fork ควรใช้ชื่อ ภาพ และ
bundle id ของตัวเอง
