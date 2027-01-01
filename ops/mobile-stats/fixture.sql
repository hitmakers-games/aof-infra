-- Disposable test database only.
CREATE TABLE play_platform_day (activity_day date, player_id bigint, platform text, event text, confirmed boolean);
CREATE TABLE play_platform_msk (activity_day date, player_id bigint, platform text, event text);
CREATE TABLE payment (player_id bigint, payment_status text, operator text, sum_rub_total numeric, sum_rub_our numeric, initiated_at timestamp);
SET timezone='Europe/Moscow';
INSERT INTO play_platform_day VALUES
    (current_date-45,3,'ANDROID','START',true),(current_date-45,3,'ANDROID','PLAY',true),
    (current_date-45,4,'ANDROID','START',true),(current_date-44,3,'WEB','PLAY',true),
    (current_date-44,3,'IOS','PLAY',true),(current_date-15,3,'ANDROID','PLAY',true),
    (current_date,1,'ANDROID','START',true),(current_date,1,'ANDROID','PLAY',true),
    (current_date,1,'IOS','PLAY',true),(current_date,2,'IOS','PLAY',true),
    (current_date,2,'WEB','PLAY',true),(current_date,3,'WEB','PLAY',true),
    (current_date,5,'IOS','PLAY',false);
INSERT INTO play_platform_msk VALUES
    (current_date,1,'IOS','PLAY'), (current_date,1,'IOS','START'),
    (current_date-45,9,'ANDROID','START'), (current_date-44,9,'WEB','PLAY');
INSERT INTO payment VALUES
    (1,'GEMS_TAKEN','playmarket',100,85,current_date+time '10:00'),
    (1,'GEMS_TAKEN','apple',200,170,current_date+time '11:00'),
    (1,'GEMS_TAKEN','robokassa',100,97,current_date+time '12:00'),
    (1,'REFUNDED','apple',999,999,current_date+time '10:00'),
    (87019,'GEMS_TAKEN','apple',111,111,current_date+time '10:00'),
    (2,'GEMS_TAKEN','rustore',0,0,current_date+time '10:00'),
    (3,'GEMS_TAKEN','xsolla',100,80,current_date-35+time '10:00'),
    (1,'GEMS_TAKEN','apple',100,85,current_date-1+time '21:00');
