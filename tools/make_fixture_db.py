#!/usr/bin/env python3
"""Builds a fake KOReader statistics.sqlite3 (schema 20221111) for manual
testing in the desktop emulator. Usage: make_fixture_db.py OUT.sqlite3"""
import random
import sqlite3
import sys
import time

SCHEMA = """
CREATE TABLE book (id integer PRIMARY KEY autoincrement, title text, authors text, notes integer,
  last_open integer, highlights integer, pages integer, series text, language text, md5 text,
  total_read_time integer, total_read_pages integer);
CREATE UNIQUE INDEX book_title_authors_md5 ON book(title, authors, md5);
CREATE TABLE page_stat_data (id_book integer, page integer NOT NULL DEFAULT 0,
  start_time integer NOT NULL DEFAULT 0, duration integer NOT NULL DEFAULT 0,
  total_pages integer NOT NULL DEFAULT 0, UNIQUE (id_book, page, start_time),
  FOREIGN KEY(id_book) REFERENCES book(id));
CREATE INDEX page_stat_data_start_time ON page_stat_data(start_time);
CREATE TABLE numbers (number INTEGER PRIMARY KEY);
WITH RECURSIVE counter AS (SELECT 1 as N UNION ALL SELECT N + 1 FROM counter WHERE N < 1000)
  INSERT INTO numbers SELECT N AS number FROM counter;
CREATE VIEW page_stat AS
  SELECT id_book, first_page + idx - 1 AS page, start_time, duration / (last_page - first_page + 1) AS duration
  FROM (SELECT id_book, page, total_pages, pages, start_time, duration,
          ((page - 1) * pages) / total_pages + 1 AS first_page,
          max(((page - 1) * pages) / total_pages + 1, (page * pages) / total_pages) AS last_page, idx
        FROM page_stat_data JOIN book ON book.id = id_book
        JOIN (SELECT number as idx FROM numbers) AS N ON idx <= (last_page - first_page + 1));
PRAGMA user_version=20221111;
"""

BOOKS = [
    ("Piranesi", "Susanna Clarke", 272, 0.63, 1),
    ("The Dispossessed", "Ursula K. Le Guin", 387, 0.12, 2),
    ("Project Hail Mary", "Andy Weir", 496, 1.0, 20),
    ("A Very Long Title That Will Certainly Need Truncating On A Small Kindle Screen", "Someone", 300, 0.4, 35),
    ("Klara and the Sun", "Kazuo Ishiguro", 320, 1.0, 50),
    ("Tomorrow, and Tomorrow, and Tomorrow", "Gabrielle Zevin", 416, 0.77, 70),
    ("Never Opened", "Nobody", 100, 0.0, None),
]


def main(out):
    random.seed(7)
    now = int(time.time())
    db = sqlite3.connect(out)
    db.executescript(SCHEMA)
    for i, (title, authors, pages, frac, days_ago) in enumerate(BOOKS, 1):
        db.execute("INSERT INTO book (id,title,authors,pages,md5,last_open,total_read_time,total_read_pages)"
                   " VALUES (?,?,?,?,?,?,0,0)", (i, title, authors, pages, "md5-%d" % i, 0))
        if days_ago is None:
            continue
        last_page = max(1, int(pages * frac))
        t = now - (days_ago + 12) * 86400
        end = now - days_ago * 86400
        page = 1
        while page <= last_page and t < end:
            dur = random.randint(30, 110)
            db.execute("INSERT INTO page_stat_data VALUES (?,?,?,?,?)", (i, page, t, dur, pages))
            page += 1
            t += dur + random.choice([5, 5, 5, 3600 * 5])
        db.execute("UPDATE book SET last_open=?, total_read_time=(SELECT SUM(duration) FROM page_stat_data"
                   " WHERE id_book=?), total_read_pages=? WHERE id=?", (min(t, end), i, page - 1, i))
    db.commit()
    db.close()


if __name__ == "__main__":
    main(sys.argv[1])
