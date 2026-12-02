# torque-4nm: torque limit tables in 4 Nm steps. See module.toml.

.set TORQUE_NO_LIMIT, 911	# Nm; a limit at or above this is no limit

# throttle_and_torque_control: table value -> Nm.
.section .patch.torque-4nm.by_rpm, "ax"
	slwi	%r0, %r0, 2

.section .patch.torque-4nm.coolant, "ax"
	slwi	%r0, %r0, 2

.section .patch.torque-4nm.no_limit, "ax"
	cmplwi	%r0, TORQUE_NO_LIMIT

# Stock cal tables rescaled to 4 Nm steps (see module.toml cal_sites).
# CAL_torque_limit_by_rpm[8x8]: 432 Nm everywhere.
.section .calsite.torque-4nm.by_rpm_table, "a"
	.rept 64
	.byte 108
	.endr

# CAL_torque_limit_by_coolant[4]: 148, 248, 432, 432 Nm (stock 150, 250, 432, 432).
.section .calsite.torque-4nm.coolant_table, "a"
	.byte 37, 62, 108, 108
