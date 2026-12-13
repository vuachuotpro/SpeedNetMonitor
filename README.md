<p align="center">
  <img src="TocDoMang/Assets.xcassets/AppIcon.appiconset/speednetmonitor.png" width="128" height="128" alt="SpeedNetMonitor Icon" />
</p>

<h1 align="center">SpeedNetMonitor</h1>

<p align="center">
  <strong>Lightweight real-time network speed monitor for the macOS menu bar.</strong><br/>
  <em>Ứng dụng hiển thị tốc độ mạng thời gian thực siêu nhẹ trên thanh menu bar của macOS.</em>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Platform-macOS%2012.0%2B-000000?logo=apple" alt="macOS 12.0+" />
  <img src="https://img.shields.io/badge/Architecture-Apple%20Silicon%20%26%20Intel-blue" alt="Universal Binary" />
  <img src="https://img.shields.io/badge/Language-Swift-orange?logo=swift" alt="Swift" />
  <img src="https://img.shields.io/badge/License-MIT-green" alt="MIT License" />
</p>

---

## English

### Overview

**SpeedNetMonitor** is a minimal, native macOS menu bar app written in Swift and AppKit. It reads raw network interface byte counters directly from the macOS kernel (`getifaddrs`) to display real-time upload and download speeds with minimal CPU and memory overhead.

### Features

- **Real-time Upload & Download Speed** in the macOS menu bar (`⬆︎` / `⬇︎`)
- **Smart Active Interface Detection**: Automatically tracks the active physical network interface (Wi-Fi / Ethernet) while filtering out loopback and virtual interfaces
- **Accurate & Smooth Readings**: Uses monotonic clock timing, 32-bit counter wrap-around handling, and lightweight EMA smoothing
- **Flexible Display Options**:
  - Toggle Upload and/or Download visibility independently
  - Switch between **Mbps** and **MB/s**
  - Fixed minimum width to prevent menu bar jitter
  - Crisp Retina & non-Retina template rendering (adapts automatically to Light & Dark Mode)
- **Bilingual Interface**: Built-in **English** and **Tiếng Việt** menu support
- **Launch at Login**: Native `SMAppService` support on macOS 13.0+
- **Universal macOS Compatibility**: Supports **macOS 12.0 (Monterey) and later** on both **Apple Silicon (arm64)** and **Intel (x86_64)** Macs

### Build from Source

1. Open `TocDoMang.xcodeproj` in **Xcode**.
2. Select the `TocDoMang` scheme (`SpeedNetMonitor.app`).
3. Press **⌘R** to run, or build a Universal Release binary from the terminal:

```bash
xcodebuild -project TocDoMang.xcodeproj \
  -scheme TocDoMang \
  -configuration Release \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  build
```

---

## Tiếng Việt

### Giới thiệu

**SpeedNetMonitor** là ứng dụng macOS thuần (Swift + AppKit) siêu nhẹ giúp theo dõi tốc độ mạng Upload / Download theo thời gian thực ngay trên thanh menu bar. Ứng dụng đọc trực tiếp bộ đếm byte từ nhân hệ điều hành (`getifaddrs`), không tốn tài nguyên CPU/RAM và không chạy tiến trình nền nặng nề.

### Tính năng nổi bật

- **Hiển thị tốc độ Upload & Download thời gian thực** ngay trên thanh menu bar (`⬆︎` / `⬇︎`)
- **Tự động chọn giao diện mạng chính**: Theo dõi interface đang có lưu lượng lớn nhất (Wi-Fi / Ethernet), tự động bỏ qua các interface ảo và loopback
- **Đo chính xác và mượt mà**: Sử dụng đồng hồ đơn điệu (monotonic clock), xử lý tràn bộ đếm 32-bit (~4 GB), kết hợp làm mịn EMA nhẹ nhàng
- **Tùy biến linh hoạt**:
  - Bật/tắt riêng từng dòng Upload hoặc Download
  - Chuyển đổi nhanh giữa **Mbps** và **MB/s**
  - Chiều rộng ổn định chống giật các biểu tượng trên menu bar
  - Tự động tương thích Light Mode / Dark Mode và hiển thị sắc nét trên cả màn hình Retina lẫn màn hình ngoài
- **Hỗ trợ song ngữ**: Có sẵn **Tiếng Việt** và **English** ngay trong menu
- **Khởi động cùng máy**: Hỗ trợ `SMAppService` gốc trên macOS 13.0 trở lên
- **Tương thích rộng trên macOS**: Hỗ trợ từ **macOS 12.0 (Monterey) trở lên**, chạy gốc trên cả máy **Apple Silicon (M1/M2/M3/M4)** và **Intel (x86_64)**

### Tự build từ mã nguồn

1. Mở file `TocDoMang.xcodeproj` bằng **Xcode**.
2. Chọn scheme `TocDoMang` (tạo ra `SpeedNetMonitor.app`).
3. Nhấn **⌘R** để chạy thử, hoặc build bản Release Universal (Apple Silicon + Intel) bằng Terminal:

```bash
xcodebuild -project TocDoMang.xcodeproj \
  -scheme TocDoMang \
  -configuration Release \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  build
```

---

## License

MIT License — see [LICENSE](LICENSE) for details.
