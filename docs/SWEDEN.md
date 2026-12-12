# اتصال تهران به سوئد

در این الگو، ترافیک WireGuard و L2TP تهران از جدول ۲۰۰ و wg-out عبور می‌کند. وقتی UDP مستقیم پاسخ نمی‌دهد، نقطهٔ مقابل WireGuard داخل تونل SSH روی TCP/443 قرار می‌گیرد. بسته شدن اتصال TCP می‌تواند هر دو مسیر را هم‌زمان مختل کند.

مسیر دوم برای Xray یک خروجی VLESS Reality به ورودی پنل سوئد روی TCP/2053 است. پنل‌ها مستقل هستند. کلاینت محلی دوم روی 127.0.0.1:10818 برای آزمایش مسیر دوم استفاده می‌شود. پروکسی اصلی روی 127.0.0.1:10808 است. برچسب egress برای مسیر اصلی و se-reality برای مسیر دوم استفاده می‌شود.

## فعال‌سازی پایش روی نصب موجود

این افزونه به نصب از قبل تنظیم‌شدهٔ دو سرور، curl و Python 3 نیاز دارد. قبل از فعال‌سازی، دسترسی کلید محدود SSH بات به سرور دوم و هر سه مسیر را تست کنید. کلید و فایل میزبان‌های تأییدشده در /var/lib/rdnet-se/key و /var/lib/rdnet-se/hosts قرار می‌گیرند. فرمان اجباری کلید روی سرور دوم tools/rdnet-se است. آن را با مالکیت root و سطح دسترسی ۷۰۰ نصب کنید و از گزینهٔ restrict در authorized_keys استفاده کنید.

در /etc/rdnet-link.env متغیرهای RDNET_SE_HOST و RDNET_EXIT_IP را به ترتیب برابر نام میزبان سوئد و آدرس خروجی مورد انتظار قرار دهید. هنگام تغییر ارائه‌دهندهٔ خروجی، مقدار دوم را هم به‌روز کنید.

```bash
sudo install -m 750 tools/rdnet-link-status /usr/local/sbin/
sudo install -m 644 bot/rdnet-link.{service,timer} /etc/systemd/system/
sudo mkdir -p /etc/systemd/system/rdnet-bot.service.d
printf '[Service]\nEnvironmentFile=/etc/rdnet-link.env\n' | sudo tee /etc/systemd/system/rdnet-bot.service.d/link.conf
sudo systemctl daemon-reload
sudo systemctl enable --now rdnet-link.timer
sudo systemctl start rdnet-link.service
cat /run/rdnet-link.json
sudo systemctl restart rdnet-bot
```

نسخهٔ جدید بات و helper را با هم نصب کنید. دستور /route در گفت‌وگوی خصوصی مدیر زمان درخواست HTTPS را نشان می‌دهد. گزارش قدیمی‌تر از ۱۳۰ ثانیه نامعتبر است. بات تغییر وضعیت پایدار را پس از دو مشاهده به مالک اطلاع می‌دهد. قطع کامل ارتباط با تلگرام می‌تواند تحویل هشدار را به تأخیر بیندازد.

## تغییر مسیر پنل

ابزارهای rdnet-panel-route و rdnet-panel-failover مخصوص نصب SQLite با کلید xrayTemplateConfig و فایل محلی /etc/alex-server/sweden-backup.json هستند. ابزار دوم به RDNET_EXIT_IP نیاز دارد. قبل از استفاده از دیتابیس نسخهٔ پشتیبان بگیرید. تغییر مسیر باعث راه‌اندازی دوبارهٔ x-ui و وقفهٔ کوتاه نشست‌ها می‌شود. این ابزارها را فقط بعد از آزمون خروجی هر دو مسیر به زمان‌بند اضافه کنید. نصب پایه این مرحله را انجام نمی‌دهد.
