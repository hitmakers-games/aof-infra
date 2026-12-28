# Подключение zazer.mobi к «Бизнес-аналитике»

На RU нужен администратор сервера с sudo и доступом к локальному PostgreSQL. В Kubernetes и Grafana повторять настройку не нужно. Перезапуск игры, доступ извне к порту PostgreSQL и мерж бэкенда для этой выгрузки не требуются.

## До установки

1. Убедитесь, что это RU-прод zazer.mobi и рабочая БД называется `aof`. Для другого имени замените его в командах ниже. Установщик рассчитан на Linux с systemd, Python 3, psql 11+, локальный сокет `/var/run/postgresql` и авторизацию peer.
2. Передайте на сервер архив `mobile-stats-RU.tar.gz` и файл контрольной суммы. Отдельно по защищённому каналу передайте `aof-mobile-RU.token`. Ключ позволяет записывать агрегаты RU. Доступа к EN и пароля от базы в нём нет. Не пересылайте его в общий чат и не прикладывайте к Jira. Поместите три файла в закрытый каталог `/root/ru-mobile`.
3. Разрешите исходящий HTTPS к `grafana.k8s.zazer.fun` на порту 443. Включите синхронизацию часов. При наличии исходящего прокси нужна поддержка проверки сертификата.

## Проверка и установка

На RU выполните под root следующие команды. В исходной игровой базе должны существовать обе таблицы. Вторая команда SQL показывает индексы дат. Для больших таблиц проверьте наличие индексов на `payment.initiated_at` и `play_platform_day.activity_day` до включения регулярной выгрузки. Установщик сам не создаёт индексы и не меняет игровые таблицы.

```sh
sudo -i
cd /root/ru-mobile
chmod 600 aof-mobile-RU.token
sha256sum -c mobile-stats-RU.tar.gz.sha256
hostname
runuser -u postgres -- psql -X -d aof -c "SELECT current_database(), to_regclass('public.play_platform_day'), to_regclass('public.payment')"
runuser -u postgres -- psql -X -d aof -c "SELECT indexname, indexdef FROM pg_indexes WHERE schemaname='public' AND tablename IN ('payment','play_platform_day') AND indexdef ~ '(initiated_at|activity_day)'"
```

Если контрольная сумма не совпала, таблиц нет или это другой сервер, остановитесь. При отсутствии индекса на большой таблице платежей согласуйте с администратором создание индекса `ix_payment_taken_period` из AOF-3706 в период низкой нагрузки.

```sh
tar -xzf mobile-stats-RU.tar.gz
cd mobile-stats-RU
sh install-source.sh RU /root/ru-mobile/aof-mobile-RU.token aof
```

Установщик создаёт отдельного системного пользователя и роль PostgreSQL `aof_mobile_report` без пароля. Роль читает только нужные столбцы. Файлы службы лежат в `/opt/mobile-stats`, закрытые настройки — в `/etc/mobile-stats`. Первая загрузка выполняется сразу. Таймер включается после её успеха. Исходная копия токена в каталоге установки больше не нужна после проверки, рабочий токен хранится в `/etc/mobile-stats/ingest.token`.

## Проверка результата

```sh
systemctl is-active mobile-stats.timer
systemctl list-timers mobile-stats.timer --no-pager
systemctl show mobile-stats.service -p Result -p ExecMainStatus
journalctl -u mobile-stats.service -n 25 --no-pager
```

У таймера ожидается `active`, у последнего запуска службы — `Result=success` и `ExecMainStatus=0`. Служба типа oneshot между запусками обычно неактивна.

Откройте [RU](https://grafana.k8s.zazer.fun/d/aof-mobile/mirrorland-c2b7-mobil-nye-prilozhenija?orgId=2&var-world=RU&var-app=ALL) и [RU + EN](https://grafana.k8s.zazer.fun/d/aof-mobile/mirrorland-c2b7-mobil-nye-prilozhenija?orgId=2&var-world=ALL&var-app=ALL). Обновите страницу. При наличии свежей записи EN появится общий итог. Сравните с RU-отчётом «Где играют». Повторите проверку времени обновления через 15 минут. История за 120 предыдущих дней загружается порциями до семи дат за запуск, максимум за 17 успешных запусков.

## Если данные не появились

- При ошибке 401 или 403 проверьте, что это токен RU, он действителен и читается службой. Не печатайте его в журнал.
- При отказе локальной авторизации проверьте сокет, правило peer для этой роли и имя БД. Не ослабляйте авторизацию для других пользователей.
- При тайм-ауте проверьте план и индексы до изменения лимита в 15 секунд.
- Для повторной отправки выполните `systemctl start mobile-stats.service`. Повторный запуск не удваивает числа.

Для остановки достаточно `systemctl disable --now mobile-stats.timer`. При необходимости дождитесь завершения активного запуска. Данные игры и уже загруженная история остаются на месте.
