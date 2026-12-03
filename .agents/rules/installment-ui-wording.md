# قواعد صياغة واجهة الأقساط (Installment UI Wording Rules)

يجب الالتزام بالصياغة الموحدة التالية داخل عمود **«المدفوع / المرحّل»** في جدول الأقساط (`installment_detail_screen.dart`) وعدم تغييرها في أي تعديلات مستقبلية:

1. **فصل الشروط (`if` مستقلة وليست `else if`):**
   - يُعرض كل من خصم الزيادة المسبقة والدفعة الزائدة الفعلية والترحيل الجزئي بشكل مستقل إذا انطبقت شروطها على نفس القسط.

2. **خصم زيادة مدفوعة مسبقاً (`alloc.hasExcessCarryOver` / `alloc.paidFromExcessPiasters > 0`):**
   - الصيغة الثابتة:
     `مخصوم {paidFromExcess} ج.م من زيادة مدفوعة مسبقاً`

3. **الدفعة الفعلية الزائدة (`alloc.paidRegularPiasters > 0 && alloc.paidAt != null`):**
   - يُحسب إجمالي الدفعات النقدية غير الملغاة في نفس يوم السداد (`actualPaidOnDate`)، وتُحسب الزيادة بدقة:
     `excessPiasters = actualPaidOnDate - alloc.paidRegularPiasters`
   - عندما `excessPiasters > 0`:
     - إذا وُجد `[EXCESS_TO_NEXT]` في ملاحظات دفعات ذلك اليوم:
       `تم دفع {actualPaidOnDate} ج.م — ترحيل {excessPiasters} ج.م للقسط التالي`
     - وإلا:
       `تم دفع {actualPaidOnDate} ج.م — ترحيل {excessPiasters} ج.م لآخر قسط`

4. **ترحيل الفكة / النقص الجزئي (`mergeRemainderIntoLast` / `mergeRemainderIntoNext`):**
   - الصيغة الثابتة:
     `تم ترحيل فكة {mergedRemainder} ج.م للقسط التالي` أو `تم ترحيل فكة {mergedRemainder} ج.م لآخر قسط`
     (وعند تعذر حساب الفرق بدقة: `تم ترحيل الفكة المتبقية {للقسط التالي / لآخر قسط}`).
