#!/usr/bin/env bash
set -euo pipefail

ROOT="local-sms"
ZIP_NAME="local-sms.zip"

echo "Creating project directory: $ROOT"
rm -rf "$ROOT" "$ZIP_NAME"
mkdir -p "$ROOT"/{lib,api,css}

# migrate.sql
cat > "$ROOT/migrate.sql" <<'EOF'
-- migrate.sql
-- Create database and tables for the Library Management System
CREATE DATABASE IF NOT EXISTS `library` CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;
USE `library`;

-- Users table (for authentication)
CREATE TABLE IF NOT EXISTS `users` (
  `id` INT AUTO_INCREMENT PRIMARY KEY,
  `username` VARCHAR(100) NOT NULL UNIQUE,
  `email` VARCHAR(255) NOT NULL UNIQUE,
  `password` VARCHAR(255) NOT NULL,
  `is_admin` TINYINT(1) NOT NULL DEFAULT 0,
  `created_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

-- Books table
CREATE TABLE IF NOT EXISTS `books` (
  `id` INT AUTO_INCREMENT PRIMARY KEY,
  `title` VARCHAR(255) NOT NULL,
  `author` VARCHAR(255) NOT NULL,
  `isbn` VARCHAR(50),
  `year` INT,
  `copies` INT NOT NULL DEFAULT 1,
  `created_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

-- Members table
CREATE TABLE IF NOT EXISTS `members` (
  `id` INT AUTO_INCREMENT PRIMARY KEY,
  `name` VARCHAR(255) NOT NULL,
  `email` VARCHAR(255),
  `phone` VARCHAR(50),
  `created_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

-- Loans table
CREATE TABLE IF NOT EXISTS `loans` (
  `id` INT AUTO_INCREMENT PRIMARY KEY,
  `book_id` INT NOT NULL,
  `member_id` INT NOT NULL,
  `loan_date` DATE NOT NULL DEFAULT (CURRENT_DATE),
  `return_date` DATE NULL,
  `returned` TINYINT(1) NOT NULL DEFAULT 0,
  `created_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  FOREIGN KEY (`book_id`) REFERENCES `books`(`id`) ON DELETE CASCADE,
  FOREIGN KEY (`member_id`) REFERENCES `members`(`id`) ON DELETE CASCADE
) ENGINE=InnoDB;
EOF

# db.php
cat > "$ROOT/db.php" <<'EOF'
<?php
// db.php - set your DB credentials here
define('DB_HOST', '127.0.0.1');
define('DB_USER', 'root');
define('DB_PASS', '');
define('DB_NAME', 'library');

$mysqli = new mysqli(DB_HOST, DB_USER, DB_PASS, DB_NAME);
if ($mysqli->connect_errno) {
    die("DB connection failed: " . $mysqli->connect_error);
}
$mysqli->set_charset("utf8mb4");

session_start();

function e($s) {
    return htmlspecialchars($s ?? '', ENT_QUOTES, 'UTF-8');
}
EOF

# lib/csrf.php
cat > "$ROOT/lib/csrf.php" <<'EOF'
<?php
// lib/csrf.php - simple CSRF token helpers
function csrf_token() {
    if (empty($_SESSION['_csrf_token'])) {
        $_SESSION['_csrf_token'] = bin2hex(random_bytes(24));
    }
    return $_SESSION['_csrf_token'];
}

function csrf_field() {
    $t = csrf_token();
    return '<input type="hidden" name="_csrf" value="'.htmlspecialchars($t, ENT_QUOTES).'">';
}

function csrf_check() {
    if ($_SERVER['REQUEST_METHOD'] === 'POST') {
        $token = $_POST['_csrf'] ?? '';
        if (!$token || !hash_equals($_SESSION['_csrf_token'] ?? '', $token)) {
            die('CSRF validation failed');
        }
    }
}
EOF

# lib/helpers.php
cat > "$ROOT/lib/helpers.php" <<'EOF'
<?php
// lib/helpers.php - small helpers
function is_logged_in() {
    return !empty($_SESSION['user_id']);
}

function current_user($mysqli) {
    if (!is_logged_in()) return null;
    $stmt = $mysqli->prepare("SELECT id, username, email, is_admin FROM users WHERE id = ?");
    $stmt->bind_param('i', $_SESSION['user_id']);
    $stmt->execute();
    return $stmt->get_result()->fetch_assoc();
}

function require_login() {
    if (!is_logged_in()) {
        header('Location: /login.php');
        exit;
    }
}

function require_admin($mysqli) {
    $u = current_user($mysqli);
    if (!$u || !$u['is_admin']) {
        die('Admin permissions required.');
    }
}
EOF

# lib/pagination.php
cat > "$ROOT/lib/pagination.php" <<'EOF'
<?php
// lib/pagination.php - tiny pagination helper
function paginate($total, $perPage, $currentPage, $baseUrl) {
    $pages = max(1, ceil($total / $perPage));
    $html = '<div class="pagination">';
    for ($p=1; $p<=$pages; $p++) {
        $class = $p == $currentPage ? 'active' : '';
        $html .= '<a class="'. $class .'" href="'. $baseUrl . (strpos($baseUrl,'?')===false ? '?' : '&') .'page='. $p .'">'. $p .'</a> ';
    }
    $html .= '</div>';
    return $html;
}
EOF

# index.php
cat > "$ROOT/index.php" <<'EOF'
<?php
require_once 'db.php';
require_once 'lib/helpers.php';

$user = current_user($mysqli);
?>
<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>Library Management - Dashboard</title>
  <link rel="stylesheet" href="css/style.css">
</head>
<body>
  <div class="container">
    <h1>Library Management System</h1>
    <nav>
      <a href="index.php">Dashboard</a>
      <a href="books.php">Books</a>
      <a href="members.php">Members</a>
      <a href="loans.php">Loans</a>
      <?php if (is_logged_in()): ?>
        <a href="logout.php">Logout (<?php echo e($user['username']); ?>)</a>
      <?php else: ?>
        <a href="login.php">Login</a>
        <a href="register.php">Register</a>
      <?php endif; ?>
    </nav>

    <section>
      <h2>Quick Stats</h2>
      <?php
      $res = $mysqli->query("SELECT 
        (SELECT COUNT(*) FROM books) AS books,
        (SELECT COUNT(*) FROM members) AS members,
        (SELECT COUNT(*) FROM loans WHERE returned = 0) AS currently_borrowed
      ");
      $row = $res->fetch_assoc();
      ?>
      <ul>
        <li>Total books: <?php echo e($row['books']); ?></li>
        <li>Total members: <?php echo e($row['members']); ?></li>
        <li>Currently borrowed: <?php echo e($row['currently_borrowed']); ?></li>
      </ul>
    </section>
  </div>
</body>
</html>
EOF

# login.php
cat > "$ROOT/login.php" <<'EOF'
<?php
require_once 'db.php';
require_once 'lib/csrf.php';

$errors = [];
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    csrf_check();
    $u = trim($_POST['username'] ?? '');
    $p = $_POST['password'] ?? '';
    if ($u === '' || $p === '') {
        $errors[] = "Username and password required.";
    } else {
        $stmt = $mysqli->prepare("SELECT id, password FROM users WHERE username = ?");
        $stmt->bind_param('s', $u);
        $stmt->execute();
        $row = $stmt->get_result()->fetch_assoc();
        if ($row && password_verify($p, $row['password'])) {
            $_SESSION['user_id'] = $row['id'];
            header('Location: index.php');
            exit;
        } else {
            $errors[] = "Invalid credentials.";
        }
    }
}
?>
<!doctype html>
<html>
<head><meta charset="utf-8"><title>Login</title><link rel="stylesheet" href="css/style.css"></head>
<body>
<div class="container">
  <h1>Login</h1>
  <?php if ($errors): ?><div class="errors"><?php echo e(implode('<br>', $errors)); ?></div><?php endif; ?>
  <form method="post">
    <?php echo csrf_field(); ?>
    <label>Username<br><input name="username" required></label>
    <label>Password<br><input name="password" type="password" required></label>
    <button type="submit">Login</button>
  </form>
  <p><a href="register.php">Register</a></p>
</div>
</body>
</html>
EOF

# register.php
cat > "$ROOT/register.php" <<'EOF'
<?php
require_once 'db.php';
require_once 'lib/csrf.php';

$errors = [];
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    csrf_check();
    $username = trim($_POST['username'] ?? '');
    $email = trim($_POST['email'] ?? '');
    $password = $_POST['password'] ?? '';
    if ($username === '' || $password === '') $errors[] = "Username and password required.";
    if (!$errors) {
        $hash = password_hash($password, PASSWORD_DEFAULT);
        $stmt = $mysqli->prepare("INSERT INTO users (username, email, password) VALUES (?, ?, ?)");
        $stmt->bind_param('sss', $username, $email, $hash);
        if ($stmt->execute()) {
            header('Location: login.php');
            exit;
        } else {
            $errors[] = "Registration failed. Username or email may already exist.";
        }
    }
}
?>
<!doctype html>
<html>
<head><meta charset="utf-8"><title>Register</title><link rel="stylesheet" href="css/style.css"></head>
<body>
<div class="container">
  <h1>Register</h1>
  <?php if ($errors): ?><div class="errors"><?php echo e(implode('<br>', $errors)); ?></div><?php endif; ?>
  <form method="post">
    <?php echo csrf_field(); ?>
    <label>Username<br><input name="username" required></label>
    <label>Email<br><input name="email" type="email"></label>
    <label>Password<br><input name="password" type="password" required></label>
    <button type="submit">Register</button>
  </form>
</div>
</body>
</html>
EOF

# logout.php
cat > "$ROOT/logout.php" <<'EOF'
<?php
require_once 'db.php';
session_destroy();
header('Location: index.php');
exit;
EOF

# create_admin.php
cat > "$ROOT/create_admin.php" <<'EOF'
<?php
// one-time use script to create an admin user
require_once 'db.php';
require_once 'lib/csrf.php';

if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    csrf_check();
    $username = trim($_POST['username'] ?? '');
    $email = trim($_POST['email'] ?? '');
    $password = $_POST['password'] ?? '';
    if (!$username || !$password) {
        $error = "Username and password required.";
    } else {
        $hash = password_hash($password, PASSWORD_DEFAULT);
        $stmt = $mysqli->prepare("INSERT INTO users (username, email, password, is_admin) VALUES (?, ?, ?, 1)");
        $stmt->bind_param('sss', $username, $email, $hash);
        if ($stmt->execute()) {
            $success = "Admin created. Delete this file after use for security.";
        } else {
            $error = "Failed to create admin. Maybe username/email already exists.";
        }
    }
}
?>
<!doctype html>
<html>
<head><meta charset="utf-8"><title>Create Admin</title><link rel="stylesheet" href="css/style.css"></head>
<body>
<div class="container">
  <h1>Create Admin (one-time)</h1>
  <?php if (!empty($error)): ?><div class="errors"><?php echo e($error); ?></div><?php endif; ?>
  <?php if (!empty($success)): ?><div class="success"><?php echo e($success); ?></div><?php endif; ?>
  <form method="post">
    <?php echo csrf_field(); ?>
    <label>Username<br><input name="username" required></label>
    <label>Email<br><input name="email" type="email"></label>
    <label>Password<br><input name="password" type="password" required></label>
    <button>Create Admin</button>
  </form>
</div>
</body>
</html>
EOF

# books.php and related
cat > "$ROOT/books.php" <<'EOF'
<?php
require_once 'db.php';
require_once 'lib/helpers.php';
require_once 'lib/csrf.php';

require_login();

$q = trim($_GET['q'] ?? '');
$page = max(1, intval($_GET['page'] ?? 1));
$perPage = 10;
$offset = ($page - 1) * $perPage;

$where = '';
$params = [];
$types = '';
if ($q !== '') {
    $where = "WHERE title LIKE ? OR author LIKE ? OR isbn LIKE ?";
    $like = "%$q%";
    $params = [$like, $like, $like];
    $types = 'sss';
}

$totalSql = "SELECT COUNT(*) as c FROM books $where";
$stmt = $mysqli->prepare($totalSql);
if ($where) $stmt->bind_param($types, ...$params);
$stmt->execute();
$total = $stmt->get_result()->fetch_assoc()['c'];

$sql = "SELECT * FROM books $where ORDER BY created_at DESC LIMIT ? OFFSET ?";
$stmt = $mysqli->prepare($sql);
if ($where) {
    $stmt->bind_param($types . 'ii', ...$params, $perPage, $offset);
} else {
    $stmt->bind_param('ii', $perPage, $offset);
}
$stmt->execute();
$books = $stmt->get_result()->fetch_all(MYSQLI_ASSOC);

?>
<!doctype html>
<html>
<head><meta charset="utf-8"><title>Books</title><link rel="stylesheet" href="css/style.css"></head>
<body>
<div class="container">
  <h1>Books</h1>
  <p><a href="index.php">← Dashboard</a> | <a href="add_book.php">Add Book</a></p>

  <form method="get" class="search">
    <input name="q" placeholder="Search books..." value="<?php echo e($q); ?>">
    <button>Search</button>
  </form>

  <table>
    <thead><tr><th>ID</th><th>Title</th><th>Author</th><th>ISBN</th><th>Year</th><th>Copies</th><th>Actions</th></tr></thead>
    <tbody>
      <?php foreach ($books as $b): ?>
      <tr>
        <td><?php echo e($b['id']); ?></td>
        <td><?php echo e($b['title']); ?></td>
        <td><?php echo e($b['author']); ?></td>
        <td><?php echo e($b['isbn']); ?></td>
        <td><?php echo e($b['year']); ?></td>
        <td><?php echo e($b['copies']); ?></td>
        <td>
          <a href="edit_book.php?id=<?php echo $b['id']; ?>">Edit</a> |
          <a href="delete_book.php?id=<?php echo $b['id']; ?>" onclick="return confirm('Delete?')">Delete</a>
        </td>
      </tr>
      <?php endforeach; ?>
    </tbody>
  </table>

  <?php
  require_once 'lib/pagination.php';
  echo paginate($total, $perPage, $page, 'books.php?q='.urlencode($q));
  ?>
</div>
</body>
</html>
EOF

cat > "$ROOT/add_book.php" <<'EOF'
<?php
require_once 'db.php';
require_once 'lib/helpers.php';
require_once 'lib/csrf.php';

require_login();

$errors = [];
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    csrf_check();
    $title = trim($_POST['title'] ?? '');
    $author = trim($_POST['author'] ?? '');
    $isbn = trim($_POST['isbn'] ?? '');
    $year = intval($_POST['year'] ?? 0);
    $copies = max(1, intval($_POST['copies'] ?? 1));

    if ($title === '' || $author === '') $errors[] = "Title and author are required.";

    if (!$errors) {
        $stmt = $mysqli->prepare("INSERT INTO books (title, author, isbn, year, copies) VALUES (?, ?, ?, ?, ?)");
        $stmt->bind_param('sssii', $title, $author, $isbn, $year, $copies);
        $stmt->execute();
        header("Location: books.php");
        exit;
    }
}
?>
<!doctype html>
<html><head><meta charset="utf-8"><title>Add Book</title><link rel="stylesheet" href="css/style.css"></head>
<body><div class="container">
  <h1>Add Book</h1><p><a href="books.php">← Back to Books</a></p>
  <?php if ($errors): ?><div class="errors"><?php echo e(implode('<br>', $errors)); ?></div><?php endif; ?>
  <form method="post">
    <?php echo csrf_field(); ?>
    <label>Title<br><input name="title" required></label>
    <label>Author<br><input name="author" required></label>
    <label>ISBN<br><input name="isbn"></label>
    <label>Year<br><input name="year" type="number"></label>
    <label>Copies<br><input name="copies" type="number" value="1" min="1"></label>
    <button>Add Book</button>
  </form>
</div></body></html>
EOF

cat > "$ROOT/edit_book.php" <<'EOF'
<?php
require_once 'db.php';
require_once 'lib/helpers.php';
require_once 'lib/csrf.php';

require_login();

$id = intval($_GET['id'] ?? 0);
if (!$id) { header("Location: books.php"); exit; }

$stmt = $mysqli->prepare("SELECT * FROM books WHERE id = ?");
$stmt->bind_param('i', $id);
$stmt->execute();
$book = $stmt->get_result()->fetch_assoc();
if (!$book) { header("Location: books.php"); exit; }

$errors = [];
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    csrf_check();
    $title = trim($_POST['title'] ?? '');
    $author = trim($_POST['author'] ?? '');
    $isbn = trim($_POST['isbn'] ?? '');
    $year = intval($_POST['year'] ?? 0);
    $copies = max(1, intval($_POST['copies'] ?? 1));
    if ($title === '' || $author === '') $errors[] = "Title and author are required.";
    if (!$errors) {
        $u = $mysqli->prepare("UPDATE books SET title=?, author=?, isbn=?, year=?, copies=? WHERE id=?");
        $u->bind_param('sssiii', $title, $author, $isbn, $year, $copies, $id);
        $u->execute();
        header("Location: books.php");
        exit;
    }
}
?>
<!doctype html><html><head><meta charset="utf-8"><title>Edit Book</title><link rel="stylesheet" href="css/style.css"></head>
<body><div class="container">
  <h1>Edit Book</h1><p><a href="books.php">← Back to Books</a></p>
  <?php if ($errors): ?><div class="errors"><?php echo e(implode('<br>', $errors)); ?></div><?php endif; ?>
  <form method="post">
    <?php echo csrf_field(); ?>
    <label>Title<br><input name="title" value="<?php echo e($_POST['title'] ?? $book['title']); ?>" required></label>
    <label>Author<br><input name="author" value="<?php echo e($_POST['author'] ?? $book['author']); ?>" required></label>
    <label>ISBN<br><input name="isbn" value="<?php echo e($_POST['isbn'] ?? $book['isbn']); ?>"></label>
    <label>Year<br><input name="year" type="number" value="<?php echo e($_POST['year'] ?? $book['year']); ?>"></label>
    <label>Copies<br><input name="copies" type="number" min="1" value="<?php echo e($_POST['copies'] ?? $book['copies']); ?>"></label>
    <button>Save Changes</button>
  </form>
</div></body></html>
EOF

cat > "$ROOT/delete_book.php" <<'EOF'
<?php
require_once 'db.php';
require_once 'lib/helpers.php';

require_login();

$id = intval($_GET['id'] ?? 0);
if ($id) {
    $stmt = $mysqli->prepare("DELETE FROM books WHERE id = ?");
    $stmt->bind_param('i', $id);
    $stmt->execute();
}
header("Location: books.php");
exit;
EOF

# members
cat > "$ROOT/members.php" <<'EOF'
<?php
require_once 'db.php';
require_once 'lib/helpers.php';
require_once 'lib/csrf.php';

require_login();

$q = trim($_GET['q'] ?? '');
$page = max(1, intval($_GET['page'] ?? 1));
$perPage = 10;
$offset = ($page - 1) * $perPage;

$where = '';
$params = [];
$types = '';
if ($q !== '') {
    $where = "WHERE name LIKE ? OR email LIKE ? OR phone LIKE ?";
    $like = "%$q%";
    $params = [$like, $like, $like];
    $types = 'sss';
}

$totalSql = "SELECT COUNT(*) as c FROM members $where";
$stmt = $mysqli->prepare($totalSql);
if ($where) $stmt->bind_param($types, ...$params);
$stmt->execute();
$total = $stmt->get_result()->fetch_assoc()['c'];

$sql = "SELECT * FROM members $where ORDER BY created_at DESC LIMIT ? OFFSET ?";
$stmt = $mysqli->prepare($sql);
if ($where) {
    $stmt->bind_param($types . 'ii', ...$params, $perPage, $offset);
} else {
    $stmt->bind_param('ii', $perPage, $offset);
}
$stmt->execute();
$members = $stmt->get_result()->fetch_all(MYSQLI_ASSOC);
?>
<!doctype html><html><head><meta charset="utf-8"><title>Members</title><link rel="stylesheet" href="css/style.css"></head>
<body><div class="container">
  <h1>Members</h1><p><a href="index.php">← Dashboard</a> | <a href="add_member.php">Add Member</a></p>
  <form method="get" class="search"><input name="q" placeholder="Search members..." value="<?php echo e($q); ?>"><button>Search</button></form>
  <table><thead><tr><th>ID</th><th>Name</th><th>Email</th><th>Phone</th><th>Actions</th></tr></thead><tbody>
    <?php foreach ($members as $m): ?>
      <tr>
        <td><?php echo e($m['id']); ?></td>
        <td><?php echo e($m['name']); ?></td>
        <td><?php echo e($m['email']); ?></td>
        <td><?php echo e($m['phone']); ?></td>
        <td><a href="edit_member.php?id=<?php echo $m['id']; ?>">Edit</a> | <a href="delete_member.php?id=<?php echo $m['id']; ?>" onclick="return confirm('Delete?')">Delete</a></td>
      </tr>
    <?php endforeach; ?>
  </tbody></table>
  <?php require_once 'lib/pagination.php'; echo paginate($total, $perPage, $page, 'members.php?q='.urlencode($q)); ?>
</div></body></html>
EOF

cat > "$ROOT/add_member.php" <<'EOF'
<?php
require_once 'db.php';
require_once 'lib/helpers.php';
require_once 'lib/csrf.php';

require_login();

$errors = [];
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    csrf_check();
    $name = trim($_POST['name'] ?? '');
    $email = trim($_POST['email'] ?? '');
    $phone = trim($_POST['phone'] ?? '');
    if ($name === '') $errors[] = "Name is required.";
    if (!$errors) {
        $stmt = $mysqli->prepare("INSERT INTO members (name, email, phone) VALUES (?, ?, ?)");
        $stmt->bind_param('sss', $name, $email, $phone);
        $stmt->execute();
        header("Location: members.php");
        exit;
    }
}
?>
<!doctype html><html><head><meta charset="utf-8"><title>Add Member</title><link rel="stylesheet" href="css/style.css"></head>
<body><div class="container">
  <h1>Add Member</h1><p><a href="members.php">← Back to Members</a></p>
  <?php if ($errors): ?><div class="errors"><?php echo e(implode('<br>', $errors)); ?></div><?php endif; ?>
  <form method="post">
    <?php echo csrf_field(); ?>
    <label>Name<br><input name="name" required></label>
    <label>Email<br><input name="email" type="email"></label>
    <label>Phone<br><input name="phone"></label>
    <button>Add Member</button>
  </form>
</div></body></html>
EOF

cat > "$ROOT/edit_member.php" <<'EOF'
<?php
require_once 'db.php';
require_once 'lib/helpers.php';
require_once 'lib/csrf.php';

require_login();

$id = intval($_GET['id'] ?? 0);
if (!$id) { header("Location: members.php"); exit; }

$stmt = $mysqli->prepare("SELECT * FROM members WHERE id = ?");
$stmt->bind_param('i', $id);
$stmt->execute();
$member = $stmt->get_result()->fetch_assoc();
if (!$member) { header("Location: members.php"); exit; }

$errors = [];
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    csrf_check();
    $name = trim($_POST['name'] ?? '');
    $email = trim($_POST['email'] ?? '');
    $phone = trim($_POST['phone'] ?? '');
    if ($name === '') $errors[] = "Name is required.";
    if (!$errors) {
        $u = $mysqli->prepare("UPDATE members SET name=?, email=?, phone=? WHERE id=?");
        $u->bind_param('sssi', $name, $email, $phone, $id);
        $u->execute();
        header("Location: members.php");
        exit;
    }
}
?>
<!doctype html><html><head><meta charset="utf-8"><title>Edit Member</title><link rel="stylesheet" href="css/style.css"></head>
<body><div class="container">
  <h1>Edit Member</h1><p><a href="members.php">← Back to Members</a></p>
  <?php if ($errors): ?><div class="errors"><?php echo e(implode('<br>', $errors)); ?></div><?php endif; ?>
  <form method="post">
    <?php echo csrf_field(); ?>
    <label>Name<br><input name="name" value="<?php echo e($_POST['name'] ?? $member['name']); ?>" required></label>
    <label>Email<br><input name="email" type="email" value="<?php echo e($_POST['email'] ?? $member['email']); ?>"></label>
    <label>Phone<br><input name="phone" value="<?php echo e($_POST['phone'] ?? $member['phone']); ?>"></label>
    <button>Save Changes</button>
  </form>
</div></body></html>
EOF

cat > "$ROOT/delete_member.php" <<'EOF'
<?php
require_once 'db.php';
require_once 'lib/helpers.php';

require_login();

$id = intval($_GET['id'] ?? 0);
if ($id) {
    $stmt = $mysqli->prepare("DELETE FROM members WHERE id = ?");
    $stmt->bind_param('i', $id);
    $stmt->execute();
}
header("Location: members.php");
exit;
EOF

# loans
cat > "$ROOT/loans.php" <<'EOF'
<?php
require_once 'db.php';
require_once 'lib/helpers.php';
require_once 'lib/csrf.php';

require_login();

// handle borrow
if ($_SERVER['REQUEST_METHOD'] === 'POST' && isset($_POST['action']) && $_POST['action'] === 'borrow') {
    csrf_check();
    $book_id = intval($_POST['book_id'] ?? 0);
    $member_id = intval($_POST['member_id'] ?? 0);
    if ($book_id && $member_id) {
        $a = $mysqli->prepare("SELECT copies - (SELECT COUNT(*) FROM loans WHERE book_id = ? AND returned = 0) AS available FROM books WHERE id = ?");
        $a->bind_param('ii', $book_id, $book_id);
        $a->execute();
        $avail = $a->get_result()->fetch_assoc();
        if ($avail && intval($avail['available']) > 0) {
            $ins = $mysqli->prepare("INSERT INTO loans (book_id, member_id, loan_date) VALUES (?, ?, CURDATE())");
            $ins->bind_param('ii', $book_id, $member_id);
            $ins->execute();
        } else {
            $error = "Selected book is not available.";
        }
    }
}

// handle return
if (isset($_GET['return']) && intval($_GET['return'])) {
    $loan_id = intval($_GET['return']);
    $u = $mysqli->prepare("UPDATE loans SET returned = 1, return_date = CURDATE() WHERE id = ?");
    $u->bind_param('i', $loan_id);
    $u->execute();
    header("Location: loans.php");
    exit;
}

$q = "SELECT l.*, b.title AS book_title, m.name AS member_name
      FROM loans l
      JOIN books b ON b.id = l.book_id
      JOIN members m ON m.id = l.member_id
      ORDER BY l.created_at DESC";
$res = $mysqli->query($q);
$loans = $res->fetch_all(MYSQLI_ASSOC);

$booksRes = $mysqli->query("SELECT * FROM books ORDER BY title ASC");
$books = $booksRes->fetch_all(MYSQLI_ASSOC);
$membersRes = $mysqli->query("SELECT * FROM members ORDER BY name ASC");
$members = $membersRes->fetch_all(MYSQLI_ASSOC);
?>
<!doctype html><html><head><meta charset="utf-8"><title>Loans</title><link rel="stylesheet" href="css/style.css"></head>
<body><div class="container">
  <h1>Loans (Borrow / Return)</h1>
  <p><a href="index.php">← Dashboard</a></p>

  <section><h2>Borrow a Book</h2>
    <?php if (!empty($error)) echo '<div class="errors">'.e($error).'</div>'; ?>
    <form method="post">
      <?php echo csrf_field(); ?>
      <input type="hidden" name="action" value="borrow">
      <label>Book<br>
        <select name="book_id" required>
          <option value="">-- Select Book --</option>
          <?php foreach ($books as $b):
            $s = $mysqli->prepare("SELECT copies - (SELECT COUNT(*) FROM loans WHERE book_id = ? AND returned = 0) AS available FROM books WHERE id = ?");
            $s->bind_param('ii', $b['id'], $b['id']);
            $s->execute();
            $av = $s->get_result()->fetch_assoc();
            $available = intval($av['available'] ?? 0);
          ?>
            <option value="<?php echo $b['id']; ?>"><?php echo e($b['title'].' ('.$b['author'].') - available: '.$available); ?></option>
          <?php endforeach; ?>
        </select>
      </label>
      <label>Member<br>
        <select name="member_id" required>
          <option value="">-- Select Member --</option>
          <?php foreach ($members as $m): ?>
            <option value="<?php echo $m['id']; ?>"><?php echo e($m['name']); ?></option>
          <?php endforeach; ?>
        </select>
      </label>
      <button>Borrow</button>
    </form>
  </section>

  <section><h2>All Loans</h2>
    <table><thead><tr><th>ID</th><th>Book</th><th>Member</th><th>Loan Date</th><th>Return Date</th><th>Returned</th><th>Action</th></tr></thead>
      <tbody>
        <?php foreach ($loans as $l): ?>
          <tr>
            <td><?php echo e($l['id']); ?></td>
            <td><?php echo e($l['book_title']); ?></td>
            <td><?php echo e($l['member_name']); ?></td>
            <td><?php echo e($l['loan_date']); ?></td>
            <td><?php echo e($l['return_date']); ?></td>
            <td><?php echo $l['returned'] ? 'Yes' : 'No'; ?></td>
            <td><?php if (!$l['returned']): ?><a href="loans.php?return=<?php echo $l['id']; ?>" onclick="return confirm('Mark as returned?')">Return</a><?php else: ?>—<?php endif; ?></td>
          </tr>
        <?php endforeach; ?>
      </tbody></table>
  </section>
</div></body></html>
EOF

# API endpoints
cat > "$ROOT/api/books.php" <<'EOF'
<?php
// api/books.php - simple JSON API (read-only)
require_once '../db.php';
header('Content-Type: application/json');

$q = $mysqli->real_escape_string($_GET['q'] ?? '');
$where = '';
if ($q !== '') {
    $like = "%$q%";
    $stmt = $mysqli->prepare("SELECT * FROM books WHERE title LIKE ? OR author LIKE ? OR isbn LIKE ? ORDER BY created_at DESC");
    $stmt->bind_param('sss', $like, $like, $like);
    $stmt->execute();
    $rows = $stmt->get_result()->fetch_all(MYSQLI_ASSOC);
    echo json_encode($rows);
    exit;
}
$res = $mysqli->query("SELECT * FROM books ORDER BY created_at DESC LIMIT 200");
echo json_encode($res->fetch_all(MYSQLI_ASSOC));
EOF

cat > "$ROOT/api/members.php" <<'EOF'
<?php
// api/members.php - simple JSON API (read-only)
require_once '../db.php';
header('Content-Type: application/json');
$q = $mysqli->real_escape_string($_GET['q'] ?? '');
if ($q !== '') {
    $like = "%$q%";
    $stmt = $mysqli->prepare("SELECT * FROM members WHERE name LIKE ? OR email LIKE ? OR phone LIKE ? ORDER BY created_at DESC");
    $stmt->bind_param('sss', $like, $like, $like);
    $stmt->execute();
    echo json_encode($stmt->get_result()->fetch_all(MYSQLI_ASSOC));
    exit;
}
$res = $mysqli->query("SELECT * FROM members ORDER BY created_at DESC LIMIT 200");
echo json_encode($res->fetch_all(MYSQLI_ASSOC));
EOF

# CSS
cat > "$ROOT/css/style.css" <<'EOF'
/* css/style.css - simple styles */
body { font-family: Arial, sans-serif; background: #f4f6f8; color: #222; margin:0; padding:20px; }
.container { max-width:980px; margin:0 auto; background:#fff; padding:18px; border-radius:6px; box-shadow:0 2px 8px rgba(0,0,0,0.06); }
h1 { margin-top:0; }
nav a { margin-right:12px; text-decoration:none; color:#1976d2; }
table { width:100%; border-collapse:collapse; margin-top:12px; }
table th, table td { border:1px solid #ddd; padding:8px; text-align:left; }
label { display:block; margin:8px 0; }
input[type="text"], input[type="email"], input[type="number"], select, input[type="password"] { padding:8px; width:100%; box-sizing:border-box; margin-top:4px; }
button { padding:8px 12px; background:#1976d2; color:#fff; border:none; border-radius:4px; cursor:pointer; }
button:hover { opacity:0.95; }
.errors { background:#ffe6e6; color:#990000; padding:8px; margin-bottom:12px; border-radius:4px; }
.success { background:#e6ffe6; color:#007700; padding:8px; margin-bottom:12px; border-radius:4px; }
.search { margin:12px 0; }
.pagination { margin-top:12px; }
.pagination a { padding:6px 8px; border:1px solid #ddd; margin-right:4px; text-decoration:none; color:#1976d2; }
.pagination a.active { background:#1976d2; color:#fff; }
EOF

# README.md (use markdown block inside file)
cat > "$ROOT/README.md" <<'EOF'
# Library Management System (PHP + MySQL)

This repository contains a simple Library Management System using plain PHP, MySQL, HTML and CSS.

Included features:
- Books CRUD (search + pagination)
- Members CRUD (search + pagination)
- Loans: borrow & return
- User authentication (register, login, logout)
- One-time create_admin.php to create the first admin
- API endpoints for books and members (JSON)
- CSRF token protection for forms
- migrate.sql to create database and tables

Quick setup
1. Create a MySQL database and import migrate.sql:
   mysql -u root -p < migrate.sql

2. Edit `db.php` and supply your DB credentials (DB_HOST, DB_USER, DB_PASS, DB_NAME).

3. Place files in your webserver root (or a subfolder). Ensure `lib/` and `css/` folders are present.

4. Create first admin:
   - Either register via the web registration page and then manually update `is_admin` in the `users` table, or
   - Use `create_admin.php` (visit it in your browser), create the admin, then delete `create_admin.php` for security.

5. Start using the app:
   - Open `index.php` in your browser.

Security notes:
- This is a minimal app for learning/demo. For production:
  - Use HTTPS.
  - Harden session settings.
  - Add rate-limiting and stronger validation.
  - Consider using a modern framework with better structured code and CSRF libraries.
EOF

# .gitignore
cat > "$ROOT/.gitignore" <<'EOF'
/vendor/
/node_modules/
.env
.DS_Store
EOF

echo "All files created under $ROOT/ — creating zip $ZIP_NAME"
zip -r "$ZIP_NAME" "$ROOT" >/dev/null

echo "Done. Created $ZIP_NAME"
ls -lh "$ZIP_NAME"
EOF