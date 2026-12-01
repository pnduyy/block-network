# block-network
Block network on window
Block / Unblock Network
Script PowerShell để khóa mạng cho toàn bộ máy Windows (mọi tài khoản): chặn hết mạng, hoặc chỉ cho phép kết nối một mạng Wi-Fi duy nhất, và mở khóa lại khi cần.

Thành phần
File	Mô tả
block-unblock_network.ps1	Script chính: menu tương tác hoặc chạy bằng tham số.
RUN-block_unblock_network.bat	File chạy nhanh: gọi script với -ExecutionPolicy Bypass và giữ cửa sổ mở (-NoExit).
Yêu cầu
Windows 10/11, Windows PowerShell 5.1 trở lên.
Quyền Administrator (script có #Requires -RunAsAdministrator, chạy không có quyền admin sẽ báo lỗi ngay).
Có sẵn pnputil.exe, netsh.exe (mặc định trên Windows).
Cơ chế hoạt động
Script khóa mạng theo nhiều lớp:

Khóa lớp thiết bị Net (lớp chính) Ghi policy Device Installation Restrictions vào HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall\Restrictions\DenyDeviceClasses để chặn cài thiết bị thuộc class Net {4d36e972-e325-11ce-bfc1-08002be10318}. → Không cài được card mạng mới: USB Wi-Fi, USB LAN, chia sẻ mạng qua USB điện thoại, dock... Các class khác đã có sẵn trong policy được giữ nguyên.
Xóa thiết bị mạng cũ không đang cắm (đã từng cài) → cắm lại sẽ phải cài mới → bị lớp 1 chặn.
Xử lý thiết bị mạng phần cứng đang có (bus PCI, USB, BTH, SD, ACPI, PCMCIA):
Disable: vô hiệu hóa. Admin có thể bật lại trong Device Manager, user thường thì không.
Remove: gỡ cài đặt. Khi class Net đang khóa, Windows không cài lại được, kể cả khi Scan for hardware changes hay khởi động lại.
Bộ lọc Wi-Fi (netsh wlan add filter): chặn mọi mạng Wi-Fi, hoặc chỉ cho phép một SSID.
Firewall (lớp phụ): thêm rule chặn traffic vào/ra (nhóm rule NetLock).
Adapter ảo (WAN Miniport, Hyper-V, VPN) không bị đụng tới, firewall sẽ chặn chúng.

Các chế độ
Chế độ	Thiết bị	Wi-Fi	Firewall
Block	Disable hoặc Remove toàn bộ card mạng phần cứng	Chặn tất cả	NetLock-Block-All-In/Out: chặn mọi interface
WifiOnly	Giữ card Wi-Fi, disable các card khác	Chỉ cho phép 1 SSID	NetLock-Block-Wired-In/Out: chặn Wired + RemoteAccess (VPN, tethering)
Unblock	Cài lại thiết bị đã gỡ, bật lại thiết bị đã disable	Xóa bộ lọc	Xóa rule của script
Status	Chỉ hiển thị trạng thái, không thay đổi gì		
Unblock chỉ gỡ đúng những gì script đã thêm. Ngoài ra nó còn:

Chạy pnputil /scan-devices để cài lại các thiết bị đã bị Remove.
Reset những thiết bị được cắm vào trong lúc bị khóa (bị đánh dấu "failed install", mã lỗi 1/18/28) để chúng cài đặt lại ngay.
Có thể chuyển thẳng giữa các chế độ (VD: từ Block/Remove sang WifiOnly), script sẽ tự khôi phục card Wi-Fi trước khi áp chế độ mới.

Lưu trạng thái
Script lưu trạng thái tại HKLM:\SOFTWARE\NetLock:

Giá trị	Nội dung
DisabledDevices	InstanceId các thiết bị script đã disable
RemovedDevices	InstanceId|Tên các thiết bị script đã gỡ
AllowedSsid	SSID được phép ở chế độ WifiOnly
WifiDenyAll	Đánh dấu đang chặn toàn bộ Wi-Fi
Nếu mất trạng thái này, Unblock sẽ bật lại tất cả card mạng phần cứng đang có.

Cách sử dụng
Cách 1: Dùng file .bat (menu)
Chuột phải RUN-block_unblock_network.bat → Run as administrator.

File .bat không tự nâng quyền. Nếu chạy bằng double-click thông thường, script sẽ báo thiếu quyền admin.

Cách 2: Menu từ PowerShell (Admin)
powershell.exe -ExecutionPolicy Bypass -File .\block-unblock_network.ps1

Menu hiển thị trạng thái hiện tại và các lựa chọn:

   [1] Block everything
   [2] Allow only one Wi-Fi network
   [U] Unblock
   [Q] Quit

[1] → chọn tiếp chế độ thiết bị: 1 Disable, 2 Remove.
[2] → chọn SSID từ danh sách Wi-Fi đã lưu trên máy (mạng đang kết nối được đánh dấu (connected)), hoặc M để gõ tên thủ công (phân biệt hoa thường).
Nếu đang kết nối qua Remote Desktop, script yêu cầu gõ YES để xác nhận trước khi chặn.
Cách 3: Dùng tham số (chạy tự động / script)
# Xem trạng thái
.\block-unblock_network.ps1 -Action Status

# Chặn toàn bộ, disable thiết bị (mặc định)
.\block-unblock_network.ps1 -Action Block

# Chặn toàn bộ, gỡ hẳn thiết bị
.\block-unblock_network.ps1 -Action Block -DeviceMode Remove

# Chỉ cho phép một mạng Wi-Fi
.\block-unblock_network.ps1 -Action WifiOnly -Ssid "Office WiFi"

# Mở khóa
.\block-unblock_network.ps1 -Action Unblock

(Chạy trong PowerShell Admin; thêm powershell.exe -ExecutionPolicy Bypass -File phía trước nếu Execution Policy chặn script.)

Tham số	Giá trị	Ghi chú
-Action	Block, WifiOnly, Unblock, Status	Bỏ trống → hiện menu
-DeviceMode	Disable (mặc định), Remove	Chỉ dùng với Block
-Ssid	Tên Wi-Fi	Bắt buộc với WifiOnly
Khi chạy bằng tham số, script không dừng chờ Enter và trả về exit code 1 nếu có lỗi, phù hợp chạy từ Task Scheduler / GPO.

Đọc kết quả Status
NET CLASS LOCK: Denied = đang khóa cài thiết bị mạng mới.
NETWORK DEVICES: [Enabled ], [Disabled], [Removed ] cho từng card.
FIREWALL RULES: rule nào đang present.
WI-FI: bộ lọc hiện tại và mạng đang kết nối.
Network: tổng kết Blocked (devices disabled/removed), WifiOnly, Unblocked hoặc Mixed (trạng thái không nhất quán, nên chạy lại Block/WifiOnly/Unblock).
Lưu ý quan trọng
⚠️ Block sẽ cắt cả truy cập từ xa (RDP, Remote PowerShell...). Chỉ thực hiện khi đang ngồi trực tiếp tại máy hoặc có cách truy cập khác.
Chuyển sang WifiOnly sẽ ngắt kết nối nếu máy đang dùng Wi-Fi khác SSID được chọn.
Nếu DenyDeviceClassesRetroactive = 1 (do policy khác đặt), script từ chối khóa vì khi đó Windows sẽ gỡ toàn bộ card mạng, kể cả Wi-Fi.
Firewall chỉ là lớp phụ: Status sẽ cảnh báo nếu Windows Firewall đang tắt ở profile nào đó, hoặc máy dùng firewall bên thứ ba.
SSID chứa dấu ngoặc kép " không được hỗ trợ.
Sau Unblock, nếu thiết bị báo Not back yet / Still not installed: cắm lại thiết bị hoặc khởi động lại máy; có thể cần driver của hãng.
Admin vẫn có thể tự gỡ khóa (sửa registry / chạy Unblock). Script nhằm ngăn user thường truy cập mạng.
