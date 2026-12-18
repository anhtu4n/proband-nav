# ProBandNav 2.0 (Smart Rider Edition) — Bản Đồ Thực, Phạt Nguội & Tiết Kiệm Pin Cho Xiaomi Smart Band 9 Pro / 10 Pro / 11 Pro

**ProBandNav 2.0** là hệ thống dẫn đường thông minh hoàn toàn miễn phí (**$0 API Key**), tối ưu chuyên sâu cho **iPhone (iOS)** ghép nối với **Xiaomi Smart Band 9 Pro bản Quốc tế (ghép nối qua Mi Fitness gốc)** và các dòng **Band 10 Pro / 11 Pro** màn hình rộng `1.74"` `336 × 480` 60Hz.

---

## Công Nghệ Tiên Tiến & An Toàn Phần Cứng Trên Bản 2.0

### 1. Bản Đồ Đường Phố Thực 100% ($0 Chi Phí Vĩnh Viễn)
- **Định tuyến chuyên biệt cho Xe máy Việt Nam (`exclude=motorway`)**: Tích hợp hệ định tuyến mở **OpenStreetMap OSRM** kết hợp **Apple MapKit** tự động né các tuyến cao tốc cấm xe máy (`CT01`, cao tốc trên cao...), kèm chế độ Ô tô và Xe đạp.
- **Dữ liệu đường phố thực 5 cấp độ + Lưu đệm ngoại tuyến**: Tự động tải và lưu cache 14 ngày trên iPhone toàn bộ lưới đường phố thực (từ hẻm nhỏ `service`, đường nội bộ `residential` tới trục chính `primary`/`trunk`, vòng xuyến và sông/kênh) từ máy chủ **OpenStreetMap Overpass** + **CDN chính thức `api.openstreetmap.org/api/0.6/map.json`**. Vẫn vẽ bản đồ thực 100% trên CPU ngay cả khi bạn khóa màn hình iPhone bỏ vào túi quần!
- **Tự động phóng to khi vào ngã rẽ (`Smart Intersection Auto-Zoom`)**: Tự phóng cận cảnh giao lộ khi còn `≤ 130 m` và thu rộng tầm nhìn trên đoạn thẳng; tự động tính lại tuyến kèm rung báo khi đi lệch đường `> 55 m`.

### 2. Hệ Thống Cảnh Báo Giao Thông & Rung Đa Nhịp Tùy Biến
- **Cảnh báo Camera Phạt Nguội (`PHẠT NGUỘI 280m`)**: Quét camera giám sát tốc độ/đèn đỏ trên hành trình từ OpenStreetMap + bộ dữ liệu điểm nóng phạt nguội tại Việt Nam, phát **chuỗi rung 3 nhịp đặc trưng (`Dài – Ngắn – Ngắn`)** trước `330 m`.
- **Ghim Phạt Nguội 1 chạm ngay trên cổ tay (`+CAM`)**: Khi đang chạy xe thấy camera mới, chạm nút **`+CAM`** ngay trên màn hình Band 9 Pro để gửi lệnh ngược về iPhone lưu vĩnh viễn tọa độ đó cho các chuyến sau.
- **Cảnh báo Cột Đèn Giao Thông (`ĐÈN GT 110m`)**: Nhận diện nút giao có đèn tín hiệu thực (`highway=traffic_signals`) nằm đúng trên lộ trình phía trước và rung nhẹ trước `140 m`.
- **Cảnh báo Tốc Độ Thực Tế (`maxspeed`)**: Đọc giới hạn tốc độ thực của từng cung đường, cho phép chỉnh dung sai (`+0` đến `+10 km/h`) và rung kép khi vượt tốc độ.

### 3. Màn Hình Luôn Sáng Liên Tục + Chống Nóng & Siêu Tiết Kiệm Pin Band 9 Pro
- **Giữ sáng liên tục (`setKeepScreenOn`) an toàn tuyệt đối**: Màn hình Band 9 Pro luôn sáng suốt chuyến đi để liếc xem ngay lập tức mà không cần lắc cổ tay mạnh; tuyệt đối không gọi các hàm `getMode`/`setMode` gây treo firmware Vela OS.
- **Nền True-Black AMOLED `#000000` (`> 81%` điểm ảnh tắt nguồn `0 mA`) + Tự hạ sáng Eco (`Eco-Dimmer`)**: Đoạn đường thẳng dài tự hạ độ sáng xuống mức mát máy (`95/255`), và tự bừng sáng (`220/255`) trước mỗi ngã rẽ, camera phạt nguội, cột đèn giao thông hoặc khi chạm tay.
- **Bộ điều tốc CPU thông minh (`Red-Light Thermal Sleep`) & Tắt GPS nội tại mặc định**: Khi dừng đèn đỏ (`≤ 2 km/h`), vòng lặp đồ họa tự ngủ sâu `0% CPU` và mặc định tận dụng GPS từ iPhone qua BLE V2 (tiết kiệm ~65% pin và triệt tiêu hiện tượng ấm cổ tay trên Band 9 Pro).

---

## Hướng Dẫn Cài Đặt & Sử Dụng Chi Tiết (iPhone + Band 9 Pro Quốc Tế)

### Bước 1: Tải file `ProBandNav-v2.1-unsigned.ipa`
1. Mở mục **Releases (`v2.1.0`)** trên kho GitHub của dự án để tải file **`ProBandNav-v2.1-unsigned.ipa`** (đã tích hợp sẵn App Icon chính thức, giao diện Obsidian Titanium mới và gói `ProBand Map 2.1` cho vòng đeo).
2. Cài đặt lên iPhone bằng phần mềm miễn phí **[Sideloadly](https://sideloadly.io/)** hoặc **[AltStore](https://altstore.io/) / SideStore** với tài khoản Apple ID cá nhân:
   - Cắm cáp iPhone vào máy tính → mở Sideloadly → kéo thả `ProBandNav-v2.1-unsigned.ipa` vào → nhập Apple ID → bấm **Start**.
   - Trên iPhone: vào **Cài đặt → Cài đặt chung → Quản lý VPN & Thiết bị** chọn **Tin cậy (Trust)** chứng chỉ cá nhân, và bật **Chế độ nhà phát triển (Developer Mode)** trong *Quyền riêng tư & Bảo mật* nếu đây là lần đầu cài app sideload.

### Bước 2: Trích xuất khóa kết nối từ Mi Fitness gốc (Chỉ làm 1 lần, hỗ trợ SQLite WAL & NSKeyedArchiver)
1. Giữ nguyên ghép đôi Band 9 Pro trong ứng dụng **Mi Fitness** gốc trên iPhone (**không hủy ghép đôi**).
2. Mở **ProBandNav 2.1** trên iPhone → chuyển sang tab **`Band 9 Pro`** → bấm **`Chọn thư mục Mi Fitness`**.
3. Duyệt tới **`Trên iPhone của tôi (On My iPhone)` → chạm vào thư mục `Mi Fitness` → bấm nút `Mở (Open)` ở góc trên bên phải**. Khóa `encryptKey` 32 ký tự hex của Band 9 Pro sẽ được trích xuất tức thì kèm phản hồi rung và lưu bảo mật vào iOS Keychain.

### Bước 3: Đẩy `ProBand Map 2.1` lên cổ tay & Dẫn đường
1. **Vuốt đóng Mi Fitness khỏi đa nhiệm iPhone** trước khi kết nối.
2. Trong tab **`Band 9 Pro`**, bấm **`Kết nối Band 9 Pro`** → bấm **`Đẩy ProBand Map 2.1 lên Band`** (chờ ~4 giây đạt 100%, ứng dụng với biểu tượng mới sẽ tự xuất hiện và mở trên vòng đeo).
3. Sang tab **`Dẫn đường`**, chọn **`Xe máy • Né CT`**, gõ địa chỉ hoặc bấm **`Dán link Google Maps`** → bấm **`Bắt đầu dẫn đường lên Band 9 Pro`**.
4. Bạn có thể khóa màn hình iPhone bỏ vào túi quần; màn hình Band 9 Pro sẽ luôn sáng và dẫn đường mượt mà suốt chuyến đi. Khi tới nơi, bấm **`Nhả Mi Fitness`** để đồng bộ sức khỏe bình thường.
