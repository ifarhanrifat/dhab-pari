-- Real instruction: migration 1028's loosening of donors_portal_pledge_
-- insert (to also allow a pledge on an 'upcoming' voting project) was
-- only ever meant to verify the mechanism works, not to ship pledging
-- on voting projects as a live capability yet. Reverting the policy
-- back to exactly what it was before 1028 -- pledges remain possible
-- only once project_accepts_donations() is true (i.e. not 'upcoming'
-- or 'announced'), same as every other donation path.
ALTER POLICY "donors_portal_pledge_insert" ON donors
  WITH CHECK (
    (tenant_id = my_tenant_id()) AND (
      (is_verified = false)
      AND (submitted_via = 'public')
      AND project_accepts_donations(project_id)
      AND (payment_status = 'pledged')
      AND (portal_user_id = current_portal_user_id())
    )
  );

-- Real test pledge created live while this was briefly open (a real
-- donor account, "Riaz_khan", Rs 10,000 against the Project 13 solar-
-- lights seed row) -- reversing it per instruction, not a real pledge
-- meant to stay on the books.
DELETE FROM donors WHERE id = 'ed35a7cc-35a8-4041-8f42-b4ef7a639daa' AND payment_status = 'pledged' AND is_verified = false;
