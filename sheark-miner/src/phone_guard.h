#ifndef SHEARK_PHONE_GUARD_H
#define SHEARK_PHONE_GUARD_H

/* Whitepaper 3.2 section 8, "ShearK, the official miner":
 * ShearK checks locally whether it is on a phone, makes no network call,
 * and exits with a clear message. Section 8 "The pool" and the solo
 * bullet are never reached on a refusal.
 * The answered card names the refused facts: an Apple machine id with
 * prefix iPhone or iPad, or any local Android fact, including tablets.
 * A local Android fact is a ro.build.* key, an Android property path,
 * ANDROID_ROOT or ANDROID_DATA, an Android marker in proc/version, or a
 * compile for Android or iOS. The exit text says ShearK will not run on
 * a phone or tablet, and that mining is only allowed on processors with
 * suitable airflow, such as a PC or laptop; phones and tablets lack it.
 */

#include <stdio.h>

#define SHEARK_PHONE_REFUSAL \
  "ShearK will not run on a phone or tablet.\n" \
  "Mining is only allowed on processors with suitable airflow, such as a PC or laptop; phones and tablets lack it.\n"

typedef struct ShearkHostFacts {
  char machine[128];
  int android;
} ShearkHostFacts;

void sheark_read_local_facts(ShearkHostFacts *facts);
void sheark_read_local_facts_at(ShearkHostFacts *facts, const char *root);
int sheark_facts_are_phone(const ShearkHostFacts *facts);
int sheark_refuse_phone(const ShearkHostFacts *facts, FILE *err);

#endif
