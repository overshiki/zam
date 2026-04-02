let rec power n =
  if n <= 0 then 1
  else 2 * power (n - 1)
in
power 10
