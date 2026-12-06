export type Role = "owner" | "manager" | "cashier";

export const ROLE_LABEL: Record<Role, string> = { owner: "เจ้าของร้าน", manager: "ผู้จัดการ", cashier: "แคชเชียร์" };

export type Permission =
  | "pos" | "production" | "production.settings" | "cash" | "customers" | "help" | "members"
  | "orders.refund" | "cash.reverse"
  | "reports" | "products" | "inventory"
  | "employees" | "settings" | "branches" | "audit" | "discount.approve" | "clock" | "attendance" | "finance";

const MATRIX: Record<Permission, Role[]> = {
  pos: ["owner", "manager", "cashier"],
  members: ["owner", "manager"],
  production: ["owner", "manager", "cashier"],
  "production.settings": ["owner", "manager"],
  cash: ["owner", "manager", "cashier"],
  customers: ["owner", "manager", "cashier"],
  help: ["owner", "manager", "cashier"],
  "orders.refund": ["owner", "manager"],
  "cash.reverse": ["owner", "manager"],
  reports: ["owner", "manager"],
  products: ["owner", "manager"],
  inventory: ["owner", "manager"],
  employees: ["owner"],
  settings: ["owner"],
  branches: ["owner"],
  clock: ["owner", "manager", "cashier"],
  attendance: ["owner", "manager"],
  audit: ["owner", "manager"],
  finance: ["owner"],
  "discount.approve": ["owner", "manager"],
};

export function can(role: Role | null | undefined, perm: Permission): boolean {
  return !!role && MATRIX[perm].includes(role);
}

export interface NavItem { href: string; label: string; labelEn: string; icon: string; perm: Permission }

export const NAV: NavItem[] = [
  { href: "/pos", label: "ขายสินค้า", labelEn: "POS", icon: "pos", perm: "pos" },
  { href: "/production", label: "งานผลิต", labelEn: "Production", icon: "flame", perm: "production" },
  { href: "/reports", label: "รายงาน", labelEn: "Reports", icon: "chart", perm: "reports" },
  { href: "/products", label: "สินค้า", labelEn: "Products", icon: "tag", perm: "products" },
  { href: "/inventory", label: "สต็อก", labelEn: "Inventory", icon: "box", perm: "inventory" },
  { href: "/branches", label: "สาขา", labelEn: "Branches", icon: "tag", perm: "branches" },
  { href: "/clock", label: "ลงเวลา", labelEn: "Time clock", icon: "check", perm: "clock" },
  { href: "/attendance", label: "เวลาทำงาน", labelEn: "Attendance", icon: "users", perm: "attendance" },
  { href: "/finance", label: "การเงินร้าน", labelEn: "Finance", icon: "wallet", perm: "finance" },
  { href: "/audit", label: "ตรวจสอบการเงิน", labelEn: "Audit", icon: "chart", perm: "audit" },
  { href: "/employees", label: "พนักงาน", labelEn: "Employees", icon: "users", perm: "employees" },
  { href: "/customers", label: "ลูกค้า", labelEn: "Customers", icon: "heart", perm: "customers" },
  { href: "/members", label: "สมาชิก", labelEn: "Members", icon: "heart", perm: "members" },
  { href: "/cash", label: "เงินเข้า-ออก", labelEn: "Cash & Expenses", icon: "wallet", perm: "cash" },
  { href: "/settings", label: "ตั้งค่า", labelEn: "Settings", icon: "gear", perm: "settings" },
  { href: "/help", label: "ช่วยเหลือ", labelEn: "Help", icon: "help", perm: "help" },
];
