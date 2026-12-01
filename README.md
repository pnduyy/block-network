# 🔒 Block / Unblock Network

![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?logo=powershell&logoColor=white)
![Windows](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D6?logo=windows&logoColor=white)
![Admin](https://img.shields.io/badge/Requires-Administrator-red)

Script PowerShell để **khóa mạng cho toàn bộ máy Windows** (mọi tài khoản): chặn hết mạng, hoặc chỉ cho phép kết nối **một mạng Wi-Fi duy nhất**, và mở khóa lại khi cần.

> [!WARNING]
> **Block sẽ cắt cả truy cập từ xa** (RDP, Remote PowerShell...). Chỉ thực hiện khi đang ngồi trực tiếp tại máy hoặc có cách truy cập khác.

## 📑 Mục lục

- [Thành phần](#-thành-phần)
- [Yêu cầu](#-yêu-cầu)
- [Cơ chế hoạt động](#️-cơ-chế-hoạt-động)
- [Các chế độ](#-các-chế-độ)
- [Cách sử dụng](#-cách-sử-dụng)
- [Lưu ý](#️-lưu-ý)

## 📦 Thành phần

| File | Mô tả |
|---|---|
| `block-unblock_network.ps1` | Script chính: menu tương tác hoặc chạy bằng tham số. |
| `RUN-block_unblock_network.bat` | File chạy nhanh: gọi script với `-ExecutionPolicy Bypass` và giữ cửa sổ mở (`-NoExit`). |

## 🧰 Yêu cầu

- Windows 10/11, Windows PowerShell **5.1** trở lên.
- **Quyền Administrator** (script có `#Requires -RunAsAdministrator`).
- Có sẵn `pnputil.exe`, `netsh.exe` (mặc định trên Windows).

## ⚙️ Cơ chế hoạt động

Script khóa mạng theo nhiều lớp, từ trong (phần cứng) ra ngoài (traffic):

```mermaid
flowchart TB
    subgraph L1["🔐 Lớp 1 - Khóa class Net (lớp chính)"]
        A["Policy DenyDeviceClasses<br/>Không cài được card mạng MỚI<br/>USB Wi-Fi, USB LAN, tethering, dock..."]
    end
    subgraph L2["🧹 Lớp 2 - Thiết bị cũ"]
        B["Xóa card mạng đã từng cài<br/>nhưng không đang cắm"]
    end
    subgraph L3["🔌 Lớp 3 - Thiết bị hiện có"]
        C1["Disable<br/>admin bật lại được"]
        C2["Remove<br/>không cài lại được khi đang khóa"]
    end
    subgraph L4["📶 Lớp 4 - Bộ lọc Wi-Fi"]
        D["netsh wlan filter<br/>chặn tất cả hoặc chỉ cho 1 SSID"]
    end
    subgraph L5["🧱 Lớp 5 - Firewall (lớp phụ)"]
        E["Rule nhóm NetLock<br/>chặn traffic vào/ra"]
    end
    L1 --> L2 --> L3 --> L4 --> L5
```

- **Lớp 1** ghi vào `HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall\Restrictions\DenyDeviceClasses` class Net `{4d36e972-e325-11ce-bfc1-08002be10318}`. Các class khác đã có sẵn trong policy được giữ nguyên.
- **Lớp 3** chỉ tác động lên card mạng phần cứng (bus `PCI`, `USB`, `BTH`, `SD`, `ACPI`, `PCMCIA`). Adapter ảo (WAN Miniport, Hyper-V, VPN) do firewall chặn.

## 🔀 Các chế độ

```mermaid
stateDiagram-v2
    direction LR
    [*] --> Unblocked
    Unblocked --> Blocked: Block
    Unblocked --> WifiOnly: WifiOnly + SSID
    Blocked --> WifiOnly: WifiOnly + SSID
    WifiOnly --> Blocked: Block
    Blocked --> Unblocked: Unblock
    WifiOnly --> Unblocked: Unblock

    state Blocked {
        direction LR
        Disable
        Remove
    }
```

| Chế độ | Thiết bị | Wi-Fi | Firewall |
|---|---|---|---|
| 🔴 **Block** | Disable hoặc Remove toàn bộ card mạng phần cứng | Chặn tất cả | `NetLock-Block-All-In/Out`: chặn mọi interface |
| 🟡 **WifiOnly** | Giữ card Wi-Fi, disable các card khác | Chỉ cho phép 1 SSID | `NetLock-Block-Wired-In/Out`: chặn Wired + RemoteAccess (VPN, tethering) |
| 🟢 **Unblock** | Cài lại thiết bị đã gỡ, bật lại thiết bị đã disable | Xóa bộ lọc | Xóa rule của script |
| ℹ️ **Status** | Chỉ hiển thị trạng thái, không thay đổi gì | | |

Có thể chuyển thẳng giữa các chế độ (VD: từ Block/Remove sang WifiOnly), script tự khôi phục card Wi-Fi trước khi áp chế độ mới.

<details>
<summary><b>Unblock làm những gì?</b></summary>

```mermaid
flowchart LR
    A[Xóa rule firewall] --> B[Xóa bộ lọc Wi-Fi]
    B --> C["Cài lại thiết bị đã Remove<br/>pnputil /scan-devices"]
    C --> D[Mở khóa class Net]
    D --> E["Reset thiết bị cắm vào lúc bị khóa<br/>failed install: mã 1/18/28"]
    E --> F[Bật lại thiết bị đã Disable]
```

Unblock chỉ gỡ đúng những gì script đã thêm, không đụng tới cấu hình khác.
</details>

<details>
<summary><b>Trạng thái lưu ở đâu?</b></summary>

Registry `HKLM:\SOFTWARE\NetLock`:

| Giá trị | Nội dung |
|---|---|
| `DisabledDevices` | InstanceId các thiết bị script đã disable |
| `RemovedDevices` | `InstanceId\|Tên` các thiết bị script đã gỡ |
| `AllowedSsid` | SSID được phép ở chế độ WifiOnly |
| `WifiDenyAll` | Đánh dấu đang chặn toàn bộ Wi-Fi |

Nếu mất trạng thái này, Unblock sẽ bật lại **tất cả** card mạng phần cứng đang có.
</details>

## 🚀 Cách sử dụng

### Cách 1: File .bat (menu)

Chuột phải `RUN-block_unblock_network.bat` → **Run as administrator**.

> [!NOTE]
> File `.bat` không tự nâng quyền. Nếu double-click bình thường, script sẽ báo thiếu quyền admin.

### Cách 2: Menu từ PowerShell (Admin)

```powershell
powershell.exe -ExecutionPolicy Bypass -File .\block-unblock_network.ps1
```

```text
==============================================================
   BLOCK / UNBLOCK NETWORK (whole machine)
   Net class lock + devices + Wi-Fi filter + firewall
==============================================================
   ...trạng thái hiện tại...

   [1] Block everything
   [2] Allow only one Wi-Fi network
   [U] Unblock
   [Q] Quit
   Choice:
```

- **[1]** → chọn chế độ thiết bị: `1` Disable, `2` Remove.
- **[2]** → chọn SSID từ danh sách Wi-Fi đã lưu (mạng đang kết nối có `(connected)`), hoặc `M` để gõ tên (phân biệt hoa thường).
- Đang dùng **Remote Desktop** thì phải gõ `YES` để xác nhận trước khi chặn.

### Cách 3: Tham số (tự động hóa)

```powershell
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
```

| Tham số | Giá trị | Ghi chú |
|---|---|---|
| `-Action` | `Block`, `WifiOnly`, `Unblock`, `Status` | Bỏ trống → hiện menu |
| `-DeviceMode` | `Disable` (mặc định), `Remove` | Chỉ dùng với `Block` |
| `-Ssid` | Tên Wi-Fi | Bắt buộc với `WifiOnly` |

> [!TIP]
> Khi chạy bằng tham số, script không dừng chờ Enter và trả về **exit code 1** nếu lỗi, phù hợp chạy từ Task Scheduler / GPO.

### Đọc kết quả Status

| Mục | Ý nghĩa |
|---|---|
| **NET CLASS LOCK** | `Denied` = đang khóa cài thiết bị mạng mới |
| **NETWORK DEVICES** | `[Enabled ]` / `[Disabled]` / `[Removed ]` cho từng card |
| **FIREWALL RULES** | Rule nào đang `present` |
| **WI-FI** | Bộ lọc hiện tại và mạng đang kết nối |
| **Network** | `Blocked (devices disabled/removed)`, `WifiOnly`, `Unblocked`, hoặc `Mixed` (không nhất quán, nên chạy lại Block/WifiOnly/Unblock) |

## ⚠️ Lưu ý

> [!CAUTION]
> Nếu `DenyDeviceClassesRetroactive = 1` (do policy khác đặt), script **từ chối khóa** vì khi đó Windows sẽ gỡ toàn bộ card mạng, kể cả Wi-Fi.

- Chuyển sang **WifiOnly** sẽ ngắt kết nối nếu máy đang dùng Wi-Fi khác SSID được chọn.
- Firewall chỉ là lớp phụ: Status sẽ cảnh báo nếu Windows Firewall đang tắt ở profile nào đó, hoặc máy dùng firewall bên thứ ba.
- SSID chứa dấu ngoặc kép `"` không được hỗ trợ.
- Sau Unblock, nếu thiết bị báo `Not back yet` / `Still not installed`: cắm lại hoặc khởi động lại máy; có thể cần driver của hãng.
- Admin vẫn tự gỡ khóa được (sửa registry / chạy Unblock). Script nhằm ngăn **user thường** truy cập mạng.
