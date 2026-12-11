package com.orders;

import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;

import java.io.*;
import java.math.BigDecimal;
import java.net.InetSocketAddress;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.sql.*;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.format.DateTimeFormatter;
import java.util.*;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;

/**
 * Orders API for the slow-queries L2 lab.
 * Each endpoint has a "slow" code path and a "fixed" code path; app.properties
 * decides which one runs (that stands in for deploying a developer's fix).
 */
public class OrdersApi {

    private static Properties cfg;
    private static BlockingQueue<Connection> pool;
    private static final DateTimeFormatter TS = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss");

    public static void main(String[] args) throws Exception {
        cfg = new Properties();
        try (InputStream in = new FileInputStream(args.length > 0 ? args[0] : "app.properties")) {
            cfg.load(in);
        }
        int poolSize = Integer.parseInt(cfg.getProperty("pool.size", "8"));
        pool = new ArrayBlockingQueue<>(poolSize);
        for (int i = 0; i < poolSize; i++) {
            pool.add(DriverManager.getConnection(cfg.getProperty("db.url"),
                    cfg.getProperty("db.user"), cfg.getProperty("db.password")));
        }
        int port = Integer.parseInt(cfg.getProperty("server.port", "8095"));
        HttpServer server = HttpServer.create(new InetSocketAddress(port), 100);
        server.setExecutor(Executors.newFixedThreadPool(16));
        server.createContext("/", OrdersApi::route);
        server.start();
        log("INFO ", "orders-api started on port " + port + " pool=" + poolSize
                + " dashboard.mode=" + mode("dashboard.mode", "join")
                + " byday.mode=" + mode("byday.mode", "range")
                + " report.mode=" + mode("report.mode", "streaming")
                + " maxHeap=" + (Runtime.getRuntime().maxMemory() / 1024 / 1024) + "MB");
    }

    // ------------------------------------------------------------------ routing

    private static void route(HttpExchange ex) {
        long t0 = System.nanoTime();
        String path = ex.getRequestURI().getPath();
        int status = 500;
        try {
            if (path.equals("/health")) {
                status = send(ex, 200, "{\"status\":\"UP\"}");
            } else if (path.matches("/customers/\\d+/orders")) {
                status = customerOrders(ex, Long.parseLong(path.split("/")[2]));
            } else if (path.equals("/customers/search")) {
                status = searchByEmail(ex, query(ex).getOrDefault("email", ""));
            } else if (path.equals("/orders/by-day")) {
                status = ordersByDay(ex, LocalDate.parse(query(ex).getOrDefault("date", LocalDate.now().toString())));
            } else if (path.equals("/dashboard/recent")) {
                status = dashboard(ex);
            } else if (path.equals("/reports/orders.csv")) {
                status = report(ex);
            } else {
                status = send(ex, 404, "{\"error\":\"not found\"}");
            }
        } catch (Exception e) {
            log("ERROR", path + " failed: " + e);
            try { status = send(ex, 500, "{\"error\":\"" + esc(String.valueOf(e.getMessage())) + "\"}"); }
            catch (IOException ignored) { }
        } finally {
            long ms = (System.nanoTime() - t0) / 1_000_000;
            String q = ex.getRequestURI().getRawQuery();
            String line = ex.getRequestMethod() + " " + path + (q == null ? "" : "?" + q) + " " + status + " " + ms + "ms";
            if (ms >= 500) log("WARN ", "SLOW " + line);
            else if (!path.equals("/health")) log("INFO ", line);
            ex.close();
        }
    }

    // ---------------------------------------------------------------- endpoints

    /** INC-01: fast only while idx_orders_customer_id exists. */
    private static int customerOrders(HttpExchange ex, long customerId) throws Exception {
        Connection c = borrow();
        try (PreparedStatement ps = c.prepareStatement(
                "SELECT id, status, total, created_at FROM orders WHERE customer_id = ? "
                        + "ORDER BY created_at DESC LIMIT 20")) {
            ps.setLong(1, customerId);
            StringBuilder sb = new StringBuilder("{\"customer_id\":" + customerId + ",\"orders\":[");
            try (ResultSet rs = ps.executeQuery()) {
                boolean first = true;
                while (rs.next()) {
                    if (!first) sb.append(',');
                    first = false;
                    sb.append("{\"id\":").append(rs.getLong(1))
                      .append(",\"status\":\"").append(rs.getString(2))
                      .append("\",\"total\":").append(rs.getBigDecimal(3))
                      .append(",\"created_at\":\"").append(rs.getTimestamp(4).toInstant()).append("\"}");
                }
            }
            return send(ex, 200, sb.append("]}").toString());
        } finally {
            giveBack(c);
        }
    }

    /** INC-03a: lower(email) needs an expression index on lower(email). */
    private static int searchByEmail(HttpExchange ex, String email) throws Exception {
        Connection c = borrow();
        try (PreparedStatement ps = c.prepareStatement(
                "SELECT id, name, email, city FROM customers WHERE lower(email) = lower(?)")) {
            ps.setString(1, email);
            StringBuilder sb = new StringBuilder("{\"results\":[");
            try (ResultSet rs = ps.executeQuery()) {
                boolean first = true;
                while (rs.next()) {
                    if (!first) sb.append(',');
                    first = false;
                    sb.append("{\"id\":").append(rs.getLong(1))
                      .append(",\"name\":\"").append(esc(rs.getString(2)))
                      .append("\",\"email\":\"").append(esc(rs.getString(3)))
                      .append("\",\"city\":\"").append(esc(rs.getString(4))).append("\"}");
                }
            }
            return send(ex, 200, sb.append("]}").toString());
        } finally {
            giveBack(c);
        }
    }

    /** INC-03b: date(created_at) = ? cannot use idx_orders_created_at; a range can. */
    private static int ordersByDay(HttpExchange ex, LocalDate day) throws Exception {
        boolean function = mode("byday.mode", "range").equals("function");
        String sql = function
                ? "SELECT count(*), coalesce(sum(total),0) FROM orders WHERE date(created_at) = ?"
                : "SELECT count(*), coalesce(sum(total),0) FROM orders WHERE created_at >= ? AND created_at < ?";
        Connection c = borrow();
        try (PreparedStatement ps = c.prepareStatement(sql)) {
            if (function) {
                ps.setObject(1, day);
            } else {
                ps.setObject(1, day.atStartOfDay());
                ps.setObject(2, day.plusDays(1).atStartOfDay());
            }
            try (ResultSet rs = ps.executeQuery()) {
                rs.next();
                return send(ex, 200, "{\"date\":\"" + day + "\",\"orders\":" + rs.getLong(1)
                        + ",\"total\":" + rs.getBigDecimal(2) + "}");
            }
        } finally {
            giveBack(c);
        }
    }

    /** INC-02: "loop" is the classic N+1 (1 query + 1 per order); "join" is one query. */
    private static int dashboard(HttpExchange ex) throws Exception {
        boolean loop = mode("dashboard.mode", "join").equals("loop");
        int queries = 0;
        StringBuilder sb = new StringBuilder();
        Connection c = borrow();
        try {
            if (loop) {
                List<long[]> rows = new ArrayList<>();
                List<BigDecimal> totals = new ArrayList<>();
                try (PreparedStatement ps = c.prepareStatement(
                        "SELECT id, customer_id, total FROM orders ORDER BY created_at DESC LIMIT 500");
                     ResultSet rs = ps.executeQuery()) {
                    queries++;
                    while (rs.next()) {
                        rows.add(new long[]{rs.getLong(1), rs.getLong(2)});
                        totals.add(rs.getBigDecimal(3));
                    }
                }
                // N+1: one extra round trip per order to fetch the customer name.
                try (PreparedStatement ps = c.prepareStatement("SELECT name FROM customers WHERE id = ?")) {
                    for (int i = 0; i < rows.size(); i++) {
                        ps.setLong(1, rows.get(i)[1]);
                        try (ResultSet rs = ps.executeQuery()) {
                            queries++;
                            rs.next();
                            appendDash(sb, rows.get(i)[0], rs.getString(1), totals.get(i));
                        }
                    }
                }
            } else {
                try (PreparedStatement ps = c.prepareStatement(
                        "SELECT o.id, c.name, o.total FROM orders o JOIN customers c ON c.id = o.customer_id "
                                + "ORDER BY o.created_at DESC LIMIT 500");
                     ResultSet rs = ps.executeQuery()) {
                    queries++;
                    while (rs.next()) appendDash(sb, rs.getLong(1), rs.getString(2), rs.getBigDecimal(3));
                }
            }
        } finally {
            giveBack(c);
        }
        return send(ex, 200, "{\"mode\":\"" + (loop ? "loop" : "join") + "\",\"db_queries\":" + queries
                + ",\"orders\":[" + sb + "]}");
    }

    private static void appendDash(StringBuilder sb, long id, String name, BigDecimal total) {
        if (sb.length() > 0) sb.append(',');
        sb.append("{\"id\":").append(id).append(",\"customer\":\"").append(esc(name))
          .append("\",\"total\":").append(total).append('}');
    }

    /** INC-04: "list" loads every order into the heap; "streaming" uses a cursor (fetchSize). */
    private static int report(HttpExchange ex) throws Exception {
        boolean streaming = mode("report.mode", "streaming").equals("streaming");
        log("INFO ", "REPORT start mode=" + (streaming ? "streaming" : "list")
                + " heapUsed=" + usedHeapMb() + "MB");
        Connection c = borrow();
        try {
            if (!streaming) {
                List<String> lines = new ArrayList<>();
                try (Statement st = c.createStatement();
                     ResultSet rs = st.executeQuery(
                             "SELECT id, customer_id, status, total, created_at FROM orders ORDER BY id")) {
                    while (rs.next()) {
                        lines.add(rs.getLong(1) + "," + rs.getLong(2) + "," + rs.getString(3) + ","
                                + rs.getBigDecimal(4) + "," + rs.getTimestamp(5).toInstant());
                    }
                }
                ex.getResponseHeaders().set("Content-Type", "text/csv");
                ex.sendResponseHeaders(200, 0);
                try (Writer w = new BufferedWriter(new OutputStreamWriter(ex.getResponseBody(), StandardCharsets.UTF_8))) {
                    w.write("id,customer_id,status,total,created_at\n");
                    for (String l : lines) { w.write(l); w.write('\n'); }
                }
                log("INFO ", "REPORT done rows=" + lines.size());
                return 200;
            }
            // Streaming: the driver only uses a server-side cursor when autocommit is off and fetchSize > 0.
            c.setAutoCommit(false);
            long rows = 0;
            try (Statement st = c.createStatement()) {
                st.setFetchSize(2000);
                try (ResultSet rs = st.executeQuery(
                        "SELECT id, customer_id, status, total, created_at FROM orders ORDER BY id")) {
                    ex.getResponseHeaders().set("Content-Type", "text/csv");
                    ex.sendResponseHeaders(200, 0);
                    try (Writer w = new BufferedWriter(new OutputStreamWriter(ex.getResponseBody(), StandardCharsets.UTF_8))) {
                        w.write("id,customer_id,status,total,created_at\n");
                        while (rs.next()) {
                            w.write(rs.getLong(1) + "," + rs.getLong(2) + "," + rs.getString(3) + ","
                                    + rs.getBigDecimal(4) + "," + rs.getTimestamp(5).toInstant() + "\n");
                            rows++;
                        }
                    }
                }
            } finally {
                c.rollback();
                c.setAutoCommit(true);
            }
            log("INFO ", "REPORT done rows=" + rows + " heapUsed=" + usedHeapMb() + "MB");
            return 200;
        } finally {
            giveBack(c);
        }
    }

    // ------------------------------------------------------------------ helpers

    private static Connection borrow() throws Exception {
        Connection c = pool.poll(10, TimeUnit.SECONDS);
        if (c == null) throw new SQLException("no free DB connection after 10s (pool.size=" + cfg.getProperty("pool.size") + ")");
        return c;
    }

    private static void giveBack(Connection c) {
        pool.offer(c);
    }

    private static String mode(String key, String def) {
        return cfg.getProperty(key, def).trim();
    }

    private static Map<String, String> query(HttpExchange ex) {
        Map<String, String> m = new HashMap<>();
        String q = ex.getRequestURI().getRawQuery();
        if (q == null) return m;
        for (String kv : q.split("&")) {
            int i = kv.indexOf('=');
            if (i > 0) m.put(kv.substring(0, i), URLDecoder.decode(kv.substring(i + 1), StandardCharsets.UTF_8));
        }
        return m;
    }

    private static int send(HttpExchange ex, int code, String body) throws IOException {
        byte[] b = body.getBytes(StandardCharsets.UTF_8);
        ex.getResponseHeaders().set("Content-Type", "application/json");
        ex.sendResponseHeaders(code, b.length);
        try (OutputStream os = ex.getResponseBody()) { os.write(b); }
        return code;
    }

    private static String esc(String s) {
        return s.replace("\\", "\\\\").replace("\"", "\\\"");
    }

    private static long usedHeapMb() {
        Runtime r = Runtime.getRuntime();
        return (r.totalMemory() - r.freeMemory()) / 1024 / 1024;
    }

    private static synchronized void log(String level, String msg) {
        System.out.println(LocalDateTime.now().format(TS) + " " + level + " " + msg);
        System.out.flush();
    }
}
