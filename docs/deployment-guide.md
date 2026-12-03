# Deploy auth.hoandat.com

IdP chạy trên server dùng chung `<SERVER_65_IP>` theo quy ước của server đó: systemd `hoandat-auth` chạy bằng user hệ thống `hoandat-auth` ở `/var/www/hoandat-auth`, nginx một file cho mỗi hostname, MongoDB native dùng chung (mỗi app một database và một user). Không dùng Docker Compose trên server này vì máy từng thiếu RAM và mongod đã giữ cổng 27017 (Jev `jev-1.13.0`, 1.00). `Dockerfile` và `docker-compose.yml` vẫn dùng được cho chạy local hoặc host khác.

## Thành phần

| Thành phần | Vị trí |
|---|---|
| DNS | Cloudflare, bản ghi `A auth.hoandat.com → <SERVER_65_IP>`, proxied; zone `hoandat.com` để SSL mode "full" |
| TLS phía origin | chứng chỉ tự ký dùng chung `/etc/pki/nginx/server.{crt,key}` (Cloudflare "full" chấp nhận) |
| nginx | `/etc/nginx/conf.d/auth.hoandat.com.conf`, bản gốc ở `infra/nginx/` |
| IP client thật | `set_real_ip_from` của Cloudflare đã đặt ở cấp `http` trên server; site chỉ chuyển `X-Forwarded-For $remote_addr`, IdP tin proxy `127.0.0.1` (`TRUST_PROXY=127.0.0.1`) |
| Process | systemd `hoandat-auth` (`infra/systemd/hoandat-auth.service`), user `hoandat-auth`, Node `/opt/node22`, cổng `127.0.0.1:4500`; log ở `journalctl -u hoandat-auth` |
| Cấu hình | `/var/www/hoandat-auth/.env` (mode 600, chủ `hoandat-auth`, sinh bởi `infra/setup-server.sh`, không bao giờ sync từ máy dev) |
| Khoá ký | `/var/www/hoandat-auth/secrets/signing-keys.json` (mode 600, chủ `hoandat-auth`, sinh trên server): một khoá EC ES256 ký mọi token theo mặc định, một khoá RSA RS256 cho ID token của client khai RS256 (ADR 0005) |
| Database | database `auth`, user `auth` chỉ có `readWrite` trên `auth` |
| Backup | `infra/backup-auth-db.sh`, cron 02:30 hằng ngày, giữ 14 ngày trong `/var/www/hoandat-auth/backups` |

**Kết nối ra ngoài ưu tiên IPv4.** IPv6 đi ra từ .65 không chạy và kết nối IPv4 đôi khi mất hơn 2 giây, nên với mặc
định của Node 22 (happy eyeballs, 250 ms mỗi địa chỉ) lời gọi qua Cloudflare hay bên thứ ba hỏng với
`AggregateError [ETIMEDOUT]`. Process chạy với `NODE_OPTIONS=--dns-result-order=ipv4first
--network-family-autoselection-attempt-timeout=2500` (`Environment=` trong `infra/systemd/hoandat-auth.service`): thử IPv4 trước, đợi mỗi địa
chỉ 2,5 giây. Kiểm: `tr '\0' '\n' < /proc/<pid>/environ | grep NODE_OPTIONS`.

Access log của nginx che token trong đường dẫn `/reset/...` (link đặt lại mật khẩu cũ; route đã bỏ theo ADR 0004 nhưng link cũ còn trong chat Telegram).

## Lần đầu

1. DNS: tạo bản ghi ở trên (proxied).
2. Dựng user deploy và secret của CI như mục "Các lần sau", rồi push `main` (hoặc chạy `infra/deploy.sh`). Bước khởi động sẽ báo lỗi ở lần đầu vì chưa có env; đó là bình thường.
3. Trên server, trong `/var/www/hoandat-auth`: `bash infra/setup-server.sh` (sinh khoá ký và `.env` với secret ngẫu nhiên; chạy lại không ghi đè).
4. Tạo user MongoDB bằng một user quản trị (trên .65 là `hoandat_admin`, thông tin nằm ở mục `SSH_SERVER_STAGING` của file server ngoài repo) (mật khẩu đọc từ stdin, không lộ qua argv):
   `bash infra/create-mongo-user.sh <admin-user> < <file-chứa-mật-khẩu-admin>`
5. nginx: chép `infra/nginx/auth.hoandat.com.conf` vào `/etc/nginx/conf.d/`, chạy `nginx -t`, rồi `systemctl reload nginx`. Bản này có khối `location ^~ /internal/ { return 404; }` (ADR 0014): kiểm sau reload bằng `curl -s -o /dev/null -w '%{http_code}' https://auth.hoandat.com/internal/growth-numbers` phải ra 404, còn `curl -s -H 'Host: auth.hoandat.com' http://127.0.0.1:4500/internal/growth-numbers` trên server ra JSON.
6. Cài phần máy chủ bằng SSH admin (xem mục "Cài phần máy chủ" dưới), rồi chạy lại workflow deploy (hoặc `infra/deploy.sh`) để khởi động unit và kiểm `/healthz`.
7. Cron backup (root): `30 2 * * * /var/www/hoandat-auth/infra/backup-auth-db.sh >> /var/log/hoandat-auth-backup.log 2>&1`. File đó (root, 755) chỉ do `infra/setup-host.sh` cài từ bản admin của `infra/`; release không chạm tới.
8. Kiểm cấu hình client (chỉ đọc), như mọi script admin trong `dist/` (mục "Chạy script admin"):
   `runuser -u hoandat-auth -- /opt/node22/bin/node --env-file=/var/www/hoandat-auth/.env /var/www/hoandat-auth/current/dist/seed-clients.mjs`.

### Chạy script admin

Script trong `dist/` (`seed-clients`, `create-indexes`, `growth-report`, `finish-account-deletion`,
`generate-signing-key`...) chạy **bằng user `hoandat-auth`**, không bao giờ bằng root (code của release là code user đó
chạy hằng ngày; root chạy nó thì một release xấu thành root):

```bash
runuser -u hoandat-auth -- /opt/node22/bin/node --env-file=/var/www/hoandat-auth/.env /var/www/hoandat-auth/current/dist/<script>.mjs [tham số]
```

File nào đặt vào `secrets/` (khoá ký, khoá Apple, khoá APNs, hash) phải thuộc `hoandat-auth`, mode 600: chép bằng
`install -o hoandat-auth -g hoandat-auth -m 600 <file> /var/www/hoandat-auth/secrets/<tên>`, không `cp`/`scp` thẳng
bằng root (file thành `root:root` và IdP không đọc được).

## Các lần sau

**Deploy khi gọi (từ 25/11/2026):** push lên `main` chỉ chạy `ci`. Xong một việc thì chạy `tools/deploy-prod.sh` của workspace `hoandat-app` (hoặc `gh workflow run deploy.yml`); mỗi tối 22:00 workflow tự chạy nếu `main` đi trước lần deploy thành công gần nhất. Workflow lấy đầu `main`, chờ `ci` của commit đó xanh rồi `.github/workflows/deploy.yml` build, đóng gói
([`infra/pack-release.sh`](../infra/pack-release.sh): `dist/ static/ brand/ infra/ package.json pnpm-lock.yaml
pnpm-workspace.yaml`), upload bằng user `hoandat-auth-deploy` vào `/var/www/hoandat-auth/ci-incoming/<id>` rồi chạy
`sudo /usr/local/sbin/hoandat-auth-activate-incoming <id>` ([`infra/activate-incoming.sh`](../infra/activate-incoming.sh)),
cuối cùng kiểm từ ngoài: discovery trả đúng `issuer`, `/healthz` 200. auth-next đứng đầu
thứ tự deploy giữa các repo: khi đổi hợp đồng, đợi deploy này xanh rồi mới deploy repo sau. Quy tắc chung:
`docs/deploy-standard.md` của workspace `hoandat-app`.

Activate (root, `flock` trên `/run/hoandat-auth-activate.lock`). Root không bao giờ làm việc trên cây mà user khác còn
chạm được:

- từ chối khi unit `hoandat-auth` chưa enable hoặc pm2 còn process `hoandat-auth` (cả hai làm cổng 4500 không thuộc
  bản mới);
- chép, không `mv`: `tar` đọc bản upload bằng chính user `hoandat-auth-deploy`, root giải nén vào thư mục mới
  `releases/.activate.XXXXXXXX` (700, chỉ root); từ chối link, file đặc biệt, thiếu bundle; bản upload bị xoá;
- cài dependency production bằng pnpm 11.9 **bằng user `hoandat-auth`** trong bản chép của nó
  (`/var/www/hoandat-auth/.deps.*`) qua `systemd-run --uid --wait --pipe --collect -p PrivateTmp=yes` (mọi process con
  chết khi xong); chỉ `node_modules` được chép về theo cách trên, link trong đó phải tương đối và không ra ngoài release;
- release thành `root:hoandat-auth` (user app chỉ đọc, người khác không vào); còn file không thuộc root hay ghi được
  cho group/others thì từ chối;
- dựng index (`dist/create-indexes.mjs`) bằng user `hoandat-auth` (cũng qua `systemd-run`) trong lúc bản cũ còn phục
  vụ; lỗi tới đây thì không đổi gì;
- symlink `current` trỏ sang bản mới, `systemctl restart hoandat-auth`, đợi 20 giây tới khi `/healthz` trả lời **và**
  process nghe cổng 4500 là `MainPID` của unit, chạy từ đúng release đó (`/proc/<pid>/cwd`); không thì trỏ lại bản
  trước, restart và thoát 1;
- giữ 5 release. `.env`, `secrets/`, `backups/` nằm ngoài các release.

Bản upload **không đổi được máy chủ**: unit systemd và chính lệnh activate chỉ cài bằng `infra/setup-host.sh` qua SSH
admin. Activate chỉ so sánh unit trong bản upload với bản đang cài, khác thì in cảnh báo và vẫn kích hoạt code; chưa có
unit thì từ chối. Lý do: khoá deploy nằm trên GitHub; nếu lộ, bản upload không được là đường lên root. Đổi unit thì sau
khi push chạy `setup-host.sh`, rồi mới deploy. Site nginx vẫn cài tay như mục "Lần đầu".

### Cài phần máy chủ (`infra/setup-host.sh`)

Chép `infra/` của một commit đã lên `origin/main` lên server bằng SSH admin (không dùng bản trong `ci-incoming/` hay
`releases/`), rồi chạy bằng root, ví dụ:

```bash
tar -czf - infra | ssh <alias root> 'd="$(mktemp -d)" && tar xzf - --no-same-owner -C "$d" && bash "$d/infra/setup-host.sh"; rc=$?; rm -rf "$d"; exit $rc'
```

Thư mục tạm luôn là `mktemp -d` mới (700, chỉ root), không đường dẫn `/tmp/<tên>` cố định mà user khác tạo trước được.

Script idempotent: tạo user hệ thống `hoandat-auth` (không shell đăng nhập), đổi chủ `.env` và `secrets/` sang user đó
(giữ mode 600/700), cho `releases/` thuộc `root:hoandat-auth`, cài `/etc/systemd/system/hoandat-auth.service` và
`/usr/local/sbin/hoandat-auth-activate-incoming` và script backup mà cron gọi (`/var/www/hoandat-auth/infra/backup-auth-db.sh`,
root, 755; đường dẫn còn từ bố cục trước khi có release), rồi giữ lock của activate, restart unit và đợi `/healthz` 20
giây. IdP đã chạy bằng systemd trên production: nếu pm2 còn process `hoandat-auth` thì script từ chối (thoát 1), không
tự xoá và không bao giờ chạy `ecosystem.config.cjs` của release bằng pm2 root; xoá tay (`pm2 delete hoandat-auth && pm2
save`, chỉ process đó) rồi chạy lại. Script không đụng nginx, nội dung `.env` hay dòng cron (cron chạy bằng root, chỉ
đọc `.env` và gọi `mongodump`).

User deploy dựng một lần: chép `infra/setup-deploy-user.sh` và `infra/activate-incoming.sh` lên server, chạy
`bash infra/setup-deploy-user.sh < hoandat-auth-deploy.pub` bằng root (thư mục gốc thành `751` để user đó đi qua tới
`ci-incoming` mà không liệt kê hay đọc được gì khác).

**Dự phòng khi CI hỏng:**

```bash
SSH_TARGET=<alias root> [SSH_OPTS="-F ssh_config"] bash infra/deploy.sh
```

Script từ chối worktree chưa sạch, `HEAD` chưa nằm trên `origin/main` hoặc CI của commit chưa xanh, chạy `lint`,
`typecheck`, build ở máy, đóng gói, upload vào `ci-incoming` **bằng user `hoandat-auth-deploy`** (`rsync
--rsync-path="runuser -u hoandat-auth-deploy -- rsync"`, giống hệt CI) rồi gọi lệnh activate đã cài. Script không bao
giờ cài lệnh activate từ bản upload: đổi `activate-incoming.sh` thì chạy `setup-host.sh` (mục trên) trước. Dependency production có `@achoo254/app-shell` và `@achoo254/brand` cài từ tag git của `achoo254/shared-next` (khung trang, `tokens.css`, `app-shell.css`, `app-shell-enhance.js` được phục vụ thẳng từ `node_modules`), nên server phải tải được từ GitHub lúc cài; lockfile ghi tarball và integrity của đúng tag.

## Dữ liệu có `tenantId` (ADR 0006, 0013)

Mọi document của IdP mang `tenantId`, giá trị luôn `primary` (tenant duy nhất, dựng từ env). Chỉ mục ghép dẫn đầu bằng `tenantId` do activate tạo trước khi restart (`dist/create-indexes.mjs` bằng user `hoandat-auth`, idempotent, in thời gian từng nhóm); script lỗi thì deploy dừng trước reload, process cũ chạy tiếp. Server không tự gắn `tenantId` cho document cũ lúc khởi động.

`.env` production không đặt `TENANT_DOMAIN` (mặc định `hoandat.com`) hay `TENANT_DISPLAY_NAME` (mặc định `appName` của `brand.config.json`). Đặt `TENANT_DOMAIN` khác thì audience đổi ngay khi deploy: kiểm trước bằng `grep -c '^TENANT_' .env` (phải ra 0).

## Xoá tài khoản dừng giữa chừng

Xoá tài khoản (ADR 0009) khoá tài khoản trước (`disabledAt`) rồi mới xoá dữ liệu. Nếu một lượt xoá lỗi giữa chừng, tài khoản còn ở trạng thái khoá và không đăng nhập được. Sau khi backup (`infra/backup-auth-db.sh`), chạy `finish-account-deletion.mjs <accountId>` như mục "Chạy script admin" (chỉ xem), rồi thêm `--confirm` để xoá phần còn lại. Script không gọi lại Apple hay back-channel logout.

## Client của app chat

App chat (repo `chat-next`, `https://chat.hoandat.com`, pm2 `chat-api` trên cùng máy) đăng nhập qua hai client `chat-web`, `chat-mobile` (`src/oidc/chat-clients.ts`). Không có client desktop: desktop dùng Chat web dạng PWA; client `chat-desktop` đã gỡ. Deploy và vận hành phía chat ở `chat-next/docs/deployment-guide.md`; bước đầu của nó là đặt `.env` của IdP:

| Env | Ý nghĩa |
|---|---|
| `CHAT_WEB_URL` | origin của web chat, production `https://chat.hoandat.com`; redirect và back-channel logout của `chat-web` nằm dưới nó |
| `CHAT_WEB_CLIENT_SECRET` | ≥ 32 ký tự, **bắt buộc** (thiếu thì IdP không khởi động); sinh trên server, cùng giá trị ghi vào `/opt/chat/.env` dưới tên `OIDC_CLIENT_SECRET`. Hai bên lệch nhau thì chat nhận `invalid_client` ở `/token` |
| `CHAT_MOBILE_REDIRECT_URI` | tuỳ chọn, mặc định `com.hoandat.chat:/auth/callback`; đổi khi app chat đổi `urlScheme` trong `brand.config.json` |

Kiểm từ ngoài: IdP biết client thì chuyển lỗi "PKCE required" về đúng redirect của nó, client lạ thì không chuyển hướng:

```bash
for c in chat-web chat-mobile chat-desktop; do  # chat-desktop đã gỡ: phải in redirect rỗng
  curl -s -o /dev/null -w "$c %{redirect_url}\n" "https://auth.hoandat.com/auth?client_id=$c&response_type=code&scope=openid" | cut -d'?' -f1
done
```

## Client của app Scribe

App Scribe (repo `scribe-next`, thư mục local `one-scribe`, `https://scribe.hoandat.com`, systemd trên cùng máy) đăng nhập qua `scribe-web` (confidential, BFF: backend đổi code, cookie phiên của Scribe), `scribe-mobile` (public native, scheme riêng) và `scribe-web-dev` (tuỳ chọn, chỉ cho dev local) — `src/oidc/scribe-clients.ts`. Các client này đến từ env bên dưới.

| Env | Ý nghĩa |
|---|---|
| `SCRIBE_WEB_URL` | origin của Scribe, mặc định `https://scribe.hoandat.com`; redirect `/api/auth/callback`, back-channel `/api/auth/backchannel-logout` |
| `SCRIBE_WEB_CLIENT_SECRET` | tuỳ chọn, ≥ 32 ký tự; có thì bật `scribe-web` + `scribe-mobile` và thẻ Scribe ở `/apps`; thiếu thì không có client web và IdP vẫn khởi động. Cùng giá trị ở tệp secret OIDC của Scribe |
| `SCRIBE_MOBILE_REDIRECT_URI` | tuỳ chọn, mặc định `com.hoandat.scribe:/auth/callback`; phải trùng URL scheme của app iPhone |
| `SCRIBE_WEB_DEV_URL` + `SCRIBE_WEB_DEV_CLIENT_SECRET` | đặt cả hai hoặc không: bật `scribe-web-dev` (redirect loopback, cổng khớp chính xác, vd `http://localhost:5174/api/auth/callback`, không back-channel) và `scribe-mobile`, để thử dev local + iOS simulator trước khi site prod có |

Kiểm từ ngoài (cùng cách như chat): `for c in scribe-web scribe-mobile scribe-web-dev; do curl -s -o /dev/null -w "$c %{redirect_url}\n" "https://auth.hoandat.com/auth?client_id=$c&response_type=code&scope=openid" | cut -d'?' -f1; done`.

## Client của Tiểu Đệ và Hành Trình

Hai app đăng nhập để biết khách có tài khoản dùng chung một kiểu client (`src/oidc/sign-in-only-clients.ts`): confidential, `client_secret_basic`, không refresh token, redirect `/auth/callback`. Tiểu Đệ chỉ có scope `openid`; Hành Trình có `openid profile email` (tên, ảnh, email cho menu tài khoản trên header).

| App | Repo, origin | Client | Biến (đặt **cả hai**, secret ≥ 32 ký tự) | Secret phía app |
|---|---|---|---|---|
| Tiểu Đệ | `tieu-de-next`, `https://tieude.hoandat.com` | `tieude-web` | `TIEUDE_WEB_URL`, `TIEUDE_WEB_CLIENT_SECRET` | `AUTH_CLIENT_SECRET` trong `/var/www/tieude/.env` |
| Hành Trình | `hanhtrinh-next`, `https://hanhtrinh.hoandat.com` | `hanhtrinh-web` | `HANHTRINH_WEB_URL`, `HANHTRINH_WEB_CLIENT_SECRET` | `AUTH_CLIENT_SECRET` trong `/etc/hanhtrinh/production.env` |

Khi đã bật, Hành Trình hiện trên `/apps`, cùng một nhóm với các app khác. Tiểu Đệ là công cụ riêng của chủ dự án (từ 30/11/2026): client vẫn dùng cho trang quản lý của nó nhưng không hiện trên `/apps` và không bao giờ được gợi ý ở màn chào mừng.

Mỗi app này cũng nhận sự kiện xoá tài khoản (ADR 0018): thêm URL nhận của nó vào `ACCOUNT_DELETED_URLS` của IdP, ví dụ Tiểu Đệ là `https://tieude.hoandat.com/api/idp/account-deleted`.

Gặp `invalid_client` dù `seed-clients` liệt kê client ⟹ bản `dist` trên server cũ: `grep -c tieude-web /var/www/hoandat-auth/current/dist/server.mjs` phải ≥ 1, không thì chạy lại `infra/deploy.sh`. Kiểm từ ngoài: `curl -s -o /dev/null -w '%{http_code}\n' "https://tieude.hoandat.com/auth/login?lang=vi&cid=probe1234567890abcdef"` → 302 sang `auth.hoandat.com/auth`, và authorize của `tieude-web` trả 303 (như `chat-web`).

Rollback: xoá hai dòng `<APP>_WEB_*` của app đó rồi reload; nút đăng nhập ở app trả lỗi, phần còn lại của app chạy bình thường.

## Client của Knowledge Base

Knowledge Base (repo `kb-next`, `https://kb.hoandat.com`, knowledge base song ngữ) dùng `kb-web` (confidential, BFF: server Knowledge Base đổi code rồi giữ phiên riêng) và `kb-web-dev` (tuỳ chọn, chỉ cho dev local) — `src/oidc/kb-clients.ts`. Không có client mobile. Scope `openid profile email`, chỉ grant `authorization_code` (không refresh token), không API resource; redirect `/auth/callback`, post-logout `/`. Khác các app ở mục trên, `kb-web` có back-channel logout `/auth/backchannel-logout` (`backchannel_logout_session_required`): đăng xuất ở IdP thì Knowledge Base huỷ phiên của nó.

| Biến | Ý nghĩa |
|---|---|
| `KB_WEB_URL` + `KB_WEB_CLIENT_SECRET` | đặt cả hai hoặc không (secret ≥ 32 ký tự; production bắt buộc https công khai): bật `kb-web` (Knowledge Base đã chuyển vào Chat nên không còn thẻ ở `/apps` hay trên màn chào mừng). Cùng secret là `AUTH_CLIENT_SECRET` trong `.env` của Knowledge Base |
| `KB_WEB_DEV_URL` + `KB_WEB_DEV_CLIENT_SECRET` | đặt cả hai hoặc không: bật `kb-web-dev` (redirect loopback cổng khớp chính xác, vd `http://localhost:5321/auth/callback`, không back-channel vì IdP không gọi được máy dev) |

Bật trên production: sinh secret thẳng vào `.env` của IdP (`printf 'KB_WEB_CLIENT_SECRET=%s\n' "$(openssl rand -base64 48 | tr -d '\n')" >> /var/www/hoandat-auth/.env`, thêm dòng `KB_WEB_URL=https://kb.hoandat.com`), chép secret sang `.env` của Knowledge Base, `systemctl restart hoandat-auth`, rồi `pnpm seed:clients` phải liệt kê `kb-web "Knowledge Base"` với back-channel `https://kb.hoandat.com/auth/backchannel-logout`.

Rollback: xoá hai dòng `KB_WEB_*` rồi reload; nút đăng nhập của Knowledge Base trả lỗi.

**Từ 03/12/2026 cả `kb-web` và `kb-web-dev` đã tắt**: Knowledge Base cũ đã gỡ (nay là mục Knowledge trong Chat), bốn biến `KB_WEB_*` đã bỏ khỏi `.env` của IdP (bản cũ `.env.bak-20261203-kb-web`), IdP thôi gửi thông báo xoá tài khoản và logout tới `kb.hoandat.com`. Tài nguyên MCP `https://kb.hoandat.com/mcp` vẫn còn trong danh sách của `tunelo-agent` cho bản tunelo cũ, gỡ cùng lần sửa tunelo. Đoạn dưới là lịch sử.

Trạng thái production (04/11/2026): cả `kb-web-dev` (`KB_WEB_DEV_URL=http://localhost:5321`) và `kb-web` (`KB_WEB_URL=https://kb.hoandat.com`) đã bật, cùng ngày Knowledge Base lên `kb.hoandat.com`. Secret của `kb-web` sinh trên server, cùng giá trị ghi vào env của Knowledge Base (`/etc/kb/production.env`). File env của IdP trước mỗi lần thay đổi được giữ trên server với hậu tố `.bak-20261104-kb` và `.bak-<stamp>-kbweb`.

## App iOS "Tài khoản" (`account-ios`, AASA, APNs)

Client `account-ios` (`src/oidc/account-ios-client.ts`) và API `/api/account` có sẵn ở tenant chính, không cần biến nào: chưa có app thì không ai dùng. Hai phần tuỳ chọn, bật khi phase 00 của plan `261020-0742-ios-account-app` xong (App ID `com.hoandat.account` với Push Notifications và Associated Domains):

| Biến | Ý nghĩa |
|---|---|
| `IOS_APP_ID` | `<TEAMID>.com.hoandat.account`. Có thì `https://auth.hoandat.com/.well-known/apple-app-site-association` trả JSON (`applinks` cho `/ios/callback`, `/ios/linked`; `webcredentials`); thiếu thì 404 và universal link không mở app |
| `APNS_KEY_PATH` | khoá APNs `.p8` (EC P-256), file secret read-only, vd `/var/www/hoandat-auth/secrets/apns-auth-key.p8` (600). Sai file thì IdP không khởi động, báo tên biến, không in nội dung |
| `APNS_KEY_ID` | Key ID 10 ký tự của khoá đó |
| `APNS_TEAM_ID` | Team ID 10 ký tự |
| `APNS_TOPIC` | bundle id của app: `com.hoandat.account` |

Bốn biến `APNS_*` đi cùng nhau; thiếu biến nào thì thông báo đẩy tắt (log cảnh báo nếu đặt dở), `PUT /api/account/push-device` vẫn trả `204` nhưng không lưu token, IdP chạy như cũ. Host APNs chọn theo `environment` mỗi thiết bị gửi lên: `sandbox` → `api.sandbox.push.apple.com` (build chạy từ Xcode), `production` → `api.push.apple.com` (TestFlight, App Store). Một khoá token-based dùng được cho cả hai.

Bật trên production (không in secret ra terminal):

1. Ở Apple Developer → Certificates, IDs & Profiles → Keys: tạo khoá có "Apple Push Notifications service (APNs)", tải `AuthKey_<KEYID>.p8` (chỉ tải được một lần; bản sao ở iCloud access-tokens). Ghi Key ID và Team ID.
2. Backup DB như mục "Các lần sau", deploy commit có `src/push/`.
3. Chép khoá lên máy: `install -m 600 -o hoandat-auth -g hoandat-auth AuthKey_<KEYID>.p8 /var/www/hoandat-auth/secrets/apns-auth-key.p8`.
4. Thêm vào `.env`: `IOS_APP_ID=<TEAMID>.com.hoandat.account`, `APNS_KEY_PATH=/var/www/hoandat-auth/secrets/apns-auth-key.p8`, `APNS_KEY_ID=<KEYID>`, `APNS_TEAM_ID=<TEAMID>`, `APNS_TOPIC=com.hoandat.account`.
5. `systemctl restart hoandat-auth`, `curl -fsS https://auth.hoandat.com/healthz`, `curl -fsS https://auth.hoandat.com/.well-known/apple-app-site-association` (phải là JSON có đúng app id, không redirect), `pnpm seed:clients` (phải có `account-ios` redirect `https://auth.hoandat.com/ios/callback https://auth.hoandat.com/ios/linked`).
6. Nginx: `/.well-known/apple-app-site-association`, `/ios/*` và `/api/account*` đi thẳng tới IdP như mọi path khác (không chặn, không redirect, không cache ở Cloudflare cho `/api/account`). Apple tải AASA qua CDN của nó; đổi `IOS_APP_ID` có thể mất tới 24 giờ mới tới máy.

Collection mới `push_devices` (có `tenantId`, unique `{tenantId, token}`, TTL `expiresAt`) tự tạo chỉ mục khi khởi động. Rollback: xoá các biến `APNS_*` (tắt đẩy) và `IOS_APP_ID` (tắt universal link) rồi reload; gỡ hẳn client thì revert commit (grant `account-ios` còn lại vô hiệu).

## Tuỳ chọn bật sau

- Sign in with Apple (ADR 0008): **bật trên production từ 27/10/2026** theo [`sign-in-with-apple.md`](sign-in-with-apple.md): Services ID `com.hoandat.auth.signin`, primary App ID `com.hoandat.scribe` (notification endpoint đã khai), khoá `C5H7DX96GZ` ở `/var/www/hoandat-auth/secrets/apple-signin-key.p8` (600), bốn biến `APPLE_*` + `APPLE_PRIMARY_APP_ID` trong `.env`; bản sao khoá và `.env` ở `ENV production/auth-hoandat/server/`. Cần cho Guideline 4.8 khi các app iOS dùng đăng nhập Google/GitHub.
- Google/GitHub (đã bật 2026-10-09): GitHub OAuth App "hoandat · Tài khoản" (owner `achoo254`, app id 3916221); Google Cloud project `hoandat-auth`, Google Auth Platform ở trạng thái "In production" (External), web client `auth.hoandat.com`. Callback lần lượt `https://auth.hoandat.com/oauth/github/callback` và `/oauth/google/callback`. Google bắt buộc link chính sách quyền riêng tư `https://auth.hoandat.com/privacy` trước khi publish.
- Telegram (đã bật 2026-10-09 với `@auth_hoandat_bot`): `TELEGRAM_BOT_TOKEN`, `TELEGRAM_BOT_USERNAME`, `TELEGRAM_WEBHOOK_SECRET` nằm trong `.env`; webhook `https://auth.hoandat.com/telegram/webhook` đặt bằng `setWebhook` với `secret_token` và `allowed_updates=["message","callback_query"]`. Khi xoay token: cập nhật `.env`, restart, đặt lại webhook.
- Audit sang Localman: điền `AUDIT_EVENTS_URL`, `AUDIT_CLIENT_ID`, `AUDIT_CLIENT_SECRET` khi Localman có endpoint.

## Số liệu tăng trưởng (ADR 0011)

Collection `client_usage` (có `tenantId`, TTL 400 ngày trên `at`) tự tạo chỉ mục khi khởi động, hoặc trước đó bằng `dist/create-indexes.mjs`. Cập nhật `/privacy` đi cùng bản này. Đọc số liệu: `growth-report.mjs` chạy như mục "Chạy script admin" (8 tuần và 28 ngày gần nhất, theo `tenantId`: chỉ còn `primary`), thêm `--weeks N` (tối đa 57), `--tenant <id>`, `--json`. Script chỉ đọc. Có sự cố thì đặt `CLIENT_USAGE_ENABLED=false` trong `.env` rồi `systemctl restart hoandat-auth`; dữ liệu đã ghi tự hết theo TTL.

Màn chào mừng tài khoản mới (ADR 0015) bật mặc định; tắt bằng `WELCOME_PAGE_ENABLED=false` trong `.env` rồi khởi động
lại, tài khoản mới về thẳng app.

## Đăng nhập cho người duyệt ứng dụng (ADR 0010)

Tắt mặc định; chỉ bật trong thời gian App Store duyệt app (tài khoản demo theo Guideline 2.1).

**Bật**

1. Sinh hash trên máy chủ sở hữu, mật khẩu đi qua stdin (không bao giờ là tham số) và hash đi thẳng vào file trên server, không lưu tạm:

   ```bash
   printf '%s' "$REVIEW_PASSWORD" | pnpm -s review-login:hash \
     | ssh -p <SSH_PORT> <user>@<SERVER_65_IP> 'umask 077; cat > /var/www/hoandat-auth/secrets/review-login.hash'
   ssh -p <SSH_PORT> <user>@<SERVER_65_IP> 'chmod 600 /var/www/hoandat-auth/secrets/review-login.hash && chown hoandat-auth:hoandat-auth /var/www/hoandat-auth/secrets/review-login.hash && ls -l /var/www/hoandat-auth/secrets/review-login.hash'
   ```

   File phải mode 600 và thuộc user `hoandat-auth` (user chạy IdP); thư mục `secrets/` không bị `infra/deploy.sh` đồng bộ. Mật khẩu dài 12–256 ký tự.
2. Thêm vào `/var/www/hoandat-auth/.env`:

   ```dotenv
   REVIEW_LOGIN_EMAIL=<email ghi trong App Review notes>
   REVIEW_LOGIN_PASSWORD_HASH_PATH=/var/www/hoandat-auth/secrets/review-login.hash
   ```

   Hai biến đi cùng nhau; thiếu một biến, email sai dạng, file đọc được bởi group/other hoặc không phải hash thì IdP không khởi động và báo tên biến (không in nội dung). Email không được là email của một tài khoản thật (đăng nhập sẽ bị từ chối).
3. `systemctl restart hoandat-auth`, `curl -fsS https://auth.hoandat.com/healthz`, `journalctl -u hoandat-auth -n 50 --no-pager`. Kiểm: trang đăng nhập có link "Tài khoản dành cho người duyệt ứng dụng"; đăng nhập bằng email + mật khẩu đó vào app Scribe được. Lần đầu tạo tài khoản `app_review` ("App Review", email chưa xác minh).
4. Ghi email và mật khẩu vào App Review Information (Sign-in required) trên App Store Connect.

Lần sai: 5 lần/IP/15 phút, 30 lần/giờ cho mọi IP; mỗi lần ghi `login.failed` (audit) và log `Review sign-in failed`.

**Tắt** (sau khi app được duyệt): xoá hai dòng `REVIEW_LOGIN_*` khỏi `.env`, restart như bước 3, xoá `secrets/review-login.hash`. Link biến mất, `/interaction/:uid/review` trả 404; tài khoản `app_review` còn nhưng không còn cách đăng nhập (xoá ở `/account` trước khi tắt nếu không cần giữ).

## Xoay khoá ký

`runuser -u hoandat-auth -- /opt/node22/bin/node /var/www/hoandat-auth/current/dist/generate-signing-key.mjs /var/www/hoandat-auth/secrets/signing-keys.json [--alg ES256|RS256]` (bằng user `hoandat-auth`, để file vẫn thuộc user đó, mode 600) thêm khoá mới ở cuối (mặc định ES256). Khoá đầu tiên **của mỗi thuật toán** ký, nên khoá mới chỉ để xác minh nếu file đã có khoá cùng thuật toán. Sau khi các app đã cache JWKS mới, chuyển khoá đó lên trước các khoá cùng thuật toán (sửa một bản chép rồi `install -o hoandat-auth -g hoandat-auth -m 600 <bản chép> /var/www/hoandat-auth/secrets/signing-keys.json`) và restart. Xem ADR 0001 mục 4 và ADR 0005.

Discovery phải quảng bá cả `ES256` và `RS256` cho ID token (OpenID Connect Discovery bắt buộc RS256); `seed-clients.mjs` (mục "Chạy script admin") báo lỗi nếu thiếu. Xoá khoá RSA khỏi file thì RS256 tự biến khỏi discovery sau restart.

## Nơi lưu secret

Ngoài server, mọi secret của IdP (Google/GitHub client, bot Telegram, admin MongoDB, bản sao `.env`) nằm ở thư mục iCloud `ENV production/auth-hoandat/secrets.json` của chủ sở hữu, không bao giờ vào repo. Từ 13/10/2026 (theo yêu cầu của chủ sở hữu) thư mục `ENV production/auth-hoandat/server/` giữ bản sao nguyên văn các tệp trên server, mode 600: `hoandat-auth.env`, `signing-keys.json` (khoá ký riêng). Khoá provisioner, khoá niêm phong Scribe và token Cloudflare của tenant không còn ở đó: huỷ khi gỡ đa tenant (ADR 0013); `.env` của Localman và Tunelo ở `ENV production/localman/server/`, `ENV production/tunelo/server/`. Chép lại sau mỗi lần đổi khoá hay `.env` (chép qua `ssh cat` vào tệp 600, so sha256 hai đầu, không in nội dung).

## Rollback

**Quay về bản phát hành trước** (cách thường dùng). 5 release gần nhất nằm trong `/var/www/hoandat-auth/releases/`. Trong
`/var/www/hoandat-auth`:

```bash
ln -sfn releases/<id-trước> current.next && mv -T current.next current
systemctl restart hoandat-auth
```

Rồi kiểm `/healthz` và `/.well-known/openid-configuration` (200) qua `https://auth.hoandat.com`.

**Tắt hẳn IdP** (phương án cuối cùng, mọi app mất đăng nhập): `systemctl stop hoandat-auth` và xoá file nginx của site (rồi `nginx -t` và reload). Database `auth` độc lập với các app khác; khôi phục từ backup: `mongorestore --gzip --archive=backups/auth-<stamp>.archive.gz --nsInclude='auth.*' --drop` với URI của user `auth`.

Bản ghi deploy cũ: git log của file này.
