import { authError } from './auth-security.js';

export function isValidEmail(value) {
  return typeof value === 'string' && value.length <= 254 && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value);
}

export function registrationUsername(value) {
  if (typeof value !== 'string') return null;
  const username = value.trim();
  return /^[\p{L}\p{N}_-]{2,32}$/u.test(username) ? username : null;
}

export function invalidUsername() {
  return authError('invalid_username', '用户名需为 2–32 位字母、数字、下划线或连字符。');
}

export function usernameTaken() {
  return authError('username_taken', '该用户名已被使用，请换一个。', 409);
}

export function verifiedProviderEmail(claims) {
  return (claims.email_verified === true || claims.email_verified === 'true') && isValidEmail(claims.email)
    ? claims.email.toLowerCase()
    : null;
}
